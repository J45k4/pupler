import { db as database } from "../db"
import { requireAuthenticatedUser } from "./auth"
import type { TimeUser } from "./time-ownership"
import { scopeTimeOwner } from "./time-ownership"
import { assertKnownFields, empty, expectNullableInteger, expectNullableString, HttpError, parseIntegerQuery, parseTimestampQuery, readJsonObject, requireBodyField, type Database } from "./core"

export const TIME_PAGE_SIZE = 50

const scope = (user: TimeUser, url: URL, allowed: string[]) => {
	for (const key of url.searchParams.keys()) {
		if (!["view", "user_id", ...allowed].includes(key)) throw new HttpError(400, `Unknown query parameter \`${key}\``)
	}
	const requested = url.searchParams.get("user_id")
	const owner = scopeTimeOwner(user, requested === null ? undefined : requested === "null" ? null : parseIntegerQuery("user_id", requested)) as number | null | undefined
	return { all: owner === undefined ? 1 : 0, owner: owner ?? null, where: owner === undefined ? {} : { user_id: owner } }
}

type UsageRow = { project_id: number; entry_count: number | bigint; total_seconds: number | bigint; latest_started_at: string }
type QuickActionRow = Omit<UsageRow, "project_id"> & { project_id: number | bigint | null; description: string; star_id: number | bigint | null }
type HistoryCursor = { at: number; id: number }

const parseHistoryCursor = (raw: string): HistoryCursor => {
	try {
		if (raw.length > 128 || !/^[A-Za-z0-9_-]+$/.test(raw)) throw new Error()
		const value = JSON.parse(Buffer.from(raw, "base64url").toString("utf8"))
		if (!value || !Number.isFinite(value.at) || !Number.isSafeInteger(value.id) || value.id <= 0) throw new Error()
		return { at: value.at, id: value.id }
	} catch {
		throw new HttpError(400, "Invalid time entry cursor")
	}
}

const historyTime = "COALESCE(julianday(started_at), 0)"
const readTimeHistory = async (db: Database, owner: ReturnType<typeof scope>, include: object, { cursor, before, offset = 0 }: {
	cursor?: HistoryCursor
	before?: string
	offset?: number
}) => {
	const conditions = ["ended_at IS NOT NULL", "(? = 1 OR user_id IS ?)"]
	const values: Array<string | number | null> = [owner.all, owner.owner]
	if (before) {
		conditions.push(`${historyTime} < julianday(?)`)
		values.push(before)
	}
	if (cursor) {
		conditions.push(`(${historyTime}, id) < (?, ?)`)
		values.push(cursor.at, cursor.id)
	}
	const rows = await db.client.$queryRawUnsafe<Array<{ id: number | bigint; at: number }>>(`
		SELECT id, ${historyTime} AS at FROM time_entries WHERE ${conditions.join(" AND ")}
		ORDER BY at DESC, id DESC LIMIT ? OFFSET ?
	`, ...values, TIME_PAGE_SIZE + 1, offset)
	const page = rows.slice(0, TIME_PAGE_SIZE).map(row => ({ at: row.at, id: Number(row.id) }))
	const entries = await db.client.timeEntry.findMany({
		where: { ...owner.where, ended_at: { not: null }, id: { in: page.map(row => row.id) } }, include,
	})
	const byId = new Map(entries.map(entry => [entry.id, entry]))
	const last = page.at(-1)
	return {
		entries: page.flatMap(row => byId.has(row.id) ? [byId.get(row.id)!] : []),
		next_cursor: rows.length > TIME_PAGE_SIZE && last ? Buffer.from(JSON.stringify(last)).toString("base64url") : null,
	}
}

export const fetchTimeHistory = async (db: Database, user: TimeUser, url: URL, include: object) => {
	const owner = scope(user, url, ["cursor", "before"])
	const rawCursor = url.searchParams.get("cursor")
	const rawBefore = url.searchParams.get("before")
	return readTimeHistory(db, owner, include, {
		cursor: rawCursor === null ? undefined : parseHistoryCursor(rawCursor),
		before: rawBefore === null ? undefined : new Date(parseTimestampQuery("before", rawBefore)).toISOString(),
	})
}

const duration = "CAST(MAX(0, ROUND((julianday(COALESCE(e.ended_at, ?)) - julianday(e.started_at)) * 86400000)) / 1000 AS INTEGER)"
// Match String.trim() for descriptions imported with surrounding whitespace.
const quickActionDescription = "TRIM(COALESCE(e.description, ''), CHAR(9, 10, 11, 12, 13, 32, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288, 65279))"

export const timeQuickActionsRoute = async (req: Request) => {
	const user = await requireAuthenticatedUser(req)
	if (req.method !== "PUT" && req.method !== "DELETE") throw new HttpError(405, "Method not allowed for this route")
	const body = await readJsonObject(req)
	assertKnownFields(body, ["project_id", "description"])
	const projectId = requireBodyField(body, "project_id", expectNullableInteger)
	const description = requireBodyField(body, "description", expectNullableString)?.trim() ?? ""
	if (projectId !== null && (!Number.isSafeInteger(projectId) || projectId <= 0)) throw new HttpError(400, "Project must be a positive integer")
	await setQuickAction(database.client, user.id, projectId, description, req.method === "PUT")
	return empty(204)
}

export const setQuickAction = async (client: Database["client"], userId: number, projectId: number | null, description: string, starred: boolean) => {
	if (starred) {
		if (projectId !== null && !await client.project.findFirst({ where: { id: projectId, archived_at: null }, select: { id: true } })) {
			throw new HttpError(404, "Active project not found")
		}
		await client.$executeRaw`
			INSERT INTO time_quick_actions (user_id, project_id, description)
			VALUES (${userId}, ${projectId}, ${description}) ON CONFLICT DO NOTHING
		`
	} else {
		await client.$executeRaw`
			DELETE FROM time_quick_actions WHERE user_id = ${userId} AND project_id IS ${projectId} AND description = ${description}
		`
	}
}

const normalizeUsage = <T extends Omit<UsageRow, "project_id">>(row: T) => ({ ...row, entry_count: Number(row.entry_count), total_seconds: Number(row.total_seconds) })

export const readQuickActions = async (client: Database["client"], userId: number, owner: ReturnType<typeof scope>, now: string, limit = Number.MAX_SAFE_INTEGER, offset = 0) => {
	const rows = await client.$queryRawUnsafe<QuickActionRow[]>(`
		WITH starred AS (
			SELECT a.project_id, a.description, a.id AS star_id
			FROM time_quick_actions a LEFT JOIN projects p ON p.id = a.project_id
			WHERE a.user_id = ? AND p.archived_at IS NULL
		), usage AS (
			SELECT e.project_id, ${quickActionDescription} AS description, COUNT(*) AS entry_count,
				SUM(${duration}) AS total_seconds, MAX(e.started_at) AS latest_started_at
			FROM time_entries e LEFT JOIN projects p ON p.id = e.project_id
			WHERE p.archived_at IS NULL AND (? = 1 OR e.user_id IS ?)
			GROUP BY e.project_id, ${quickActionDescription}
		), actions AS (
			SELECT s.project_id, s.description, COALESCE(u.entry_count, 0) AS entry_count,
				COALESCE(u.total_seconds, 0) AS total_seconds, COALESCE(u.latest_started_at, '') AS latest_started_at, s.star_id
			FROM starred s LEFT JOIN usage u ON u.project_id IS s.project_id AND u.description = s.description
			UNION ALL
			SELECT u.*, NULL AS star_id FROM usage u
			WHERE u.project_id IS NOT NULL AND NOT EXISTS (
				SELECT 1 FROM starred s WHERE s.project_id = u.project_id AND s.description = u.description
			)
		)
		SELECT * FROM actions
		ORDER BY star_id IS NULL, star_id DESC, entry_count DESC, latest_started_at DESC, project_id, description
		LIMIT MAX(0, MIN(?, MAX(8, (SELECT COUNT(*) FROM starred)) - ?)) OFFSET ?
	`, userId, now, owner.all, owner.owner, limit, offset, offset)
	return rows.map(({ star_id, project_id, ...row }) => ({ ...normalizeUsage(row), project_id: project_id === null ? null : Number(project_id), starred: star_id !== null }))
}

export const fetchTimePage = async (db: Database, user: TimeUser, url: URL, include: object) => {
	const owner = scope(user, url, ["offset"])
	const rawOffset = url.searchParams.get("offset") ?? "0"
	const offset = /^\d+$/.test(rawOffset) ? Number(rawOffset) : NaN
	if (!Number.isSafeInteger(offset) || offset < 0) throw new HttpError(400, "Offset must be a non-negative safe integer")
	const where = { ...owner.where, ended_at: { not: null } }
	const total = await db.client.timeEntry.count({ where })
	const pageOffset = Math.min(offset, Math.max(0, Math.floor((total - 1) / TIME_PAGE_SIZE) * TIME_PAGE_SIZE))
	const now = new Date().toISOString()
	const [history, running, quickActions, usageRows, historyYears] = await Promise.all([
		readTimeHistory(db, owner, include, { offset: pageOffset }),
		db.client.timeEntry.findFirst({ where: { ...owner.where, ended_at: null }, orderBy: [{ started_at: "desc" }, { id: "desc" }], include }),
		readQuickActions(db.client, user.id, owner, now),
		db.client.$queryRawUnsafe<UsageRow[]>(`
			SELECT e.project_id, COUNT(*) AS entry_count, SUM(${duration}) AS total_seconds, MAX(e.started_at) AS latest_started_at
			FROM time_entries e JOIN projects p ON p.id = e.project_id
			WHERE p.archived_at IS NULL AND (? = 1 OR e.user_id IS ?)
			GROUP BY e.project_id
		`, now, owner.all, owner.owner),
		db.client.$queryRawUnsafe<Array<{ first: string; last: string }>>(`
			SELECT strftime('%Y-%m-%dT%H:%M:%fZ', MIN(julianday(started_at))) AS first,
				strftime('%Y-%m-%dT%H:%M:%fZ', MAX(julianday(started_at))) AS last
			FROM time_entries
			WHERE ended_at IS NOT NULL AND (? = 1 OR user_id IS ?) AND julianday(started_at) IS NOT NULL
			GROUP BY strftime('%Y', started_at)
		`, owner.all, owner.owner),
	])
	const previousOwner = running ? { all: 0, owner: running.user_id } : owner
	const [previous] = await db.client.$queryRawUnsafe<Array<{ ended_at: string }>>(`
		SELECT ended_at FROM time_entries
		WHERE julianday(ended_at) IS NOT NULL AND (? = 1 OR user_id IS ?)
		ORDER BY julianday(ended_at) DESC, id DESC LIMIT 1
	`, previousOwner.all, previousOwner.owner)
	const projectUsage = usageRows.map(row => ({ ...normalizeUsage(row), project_id: Number(row.project_id) }))
	return { ...history, history_years: historyYears, total, offset: pageOffset, limit: TIME_PAGE_SIZE, running, previous_ended_at: previous?.ended_at ?? null, quick_actions: quickActions, project_usage: projectUsage }
}

export const fetchTimeDescriptions = async (db: Database, user: TimeUser, url: URL) => {
	const owner = scope(user, url, ["project_id", "q"])
	const project = parseIntegerQuery("project_id", url.searchParams.get("project_id") ?? "")
	if (project <= 0) throw new HttpError(400, "Project must be a positive integer")
	const query = (url.searchParams.get("q") ?? "").trim().toLowerCase()
	return readTimeDescriptions(db.client, owner, project, query)
}

export const readTimeDescriptions = async (client: Database["client"], owner: ReturnType<typeof scope>, project: number, query: string) => {
	const rows = await client.$queryRawUnsafe<Array<{ text: string; count: number | bigint; latest: string }>>(`
		SELECT TRIM(e.description) AS text, COUNT(*) AS count, MAX(e.started_at) AS latest
		FROM time_entries e
		WHERE e.project_id = ? AND (? = 1 OR e.user_id IS ?) AND TRIM(COALESCE(e.description, '')) <> ''
			AND INSTR(LOWER(TRIM(e.description)), ?) > 0
		GROUP BY LOWER(TRIM(e.description))
		ORDER BY latest DESC, count DESC, text LIMIT 12
	`, project, owner.all, owner.owner, query)
	return rows.map(row => ({ ...row, count: Number(row.count) }))
}
