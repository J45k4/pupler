import { mkdirSync, mkdtempSync, rmSync } from "node:fs"
import { createServer } from "node:net"
import { tmpdir } from "node:os"
import { join, resolve } from "node:path"
import { Database } from "bun:sqlite"

import { applyTestSchema } from "./test-db"

export type ApiResponse<TBody = unknown> = {
	body: TBody
	response: Response
}

type RunningServer = {
	baseUrl: string
	dbPath: string
	filesPath: string
	process: Bun.Subprocess<"ignore", "pipe", "pipe">
	tempDir: string
	sessionCookie: string
}

export type CallOptions = Omit<RequestInit, "body" | "headers"> & {
	body?: BodyInit | Record<string, unknown>
	headers?: HeadersInit
}

export const projectRoot = resolve(import.meta.dir, "..", "..")

export const getFreePort = () =>
	new Promise<number>((resolvePort, reject) => {
		const probe = createServer()

		probe.once("error", reject)
		probe.listen(0, "127.0.0.1", () => {
			const address = probe.address()
			if (!address || typeof address === "string") {
				probe.close()
				reject(new Error("Failed to allocate a port for e2e tests"))
				return
			}

			const { port } = address
			probe.close((error) => {
				if (error) {
					reject(error)
					return
				}
				resolvePort(port)
			})
		})
	})

export const waitForHealth = async (baseUrl: string, timeoutMs = 5000) => {
	const startedAt = Date.now()

	while (Date.now() - startedAt < timeoutMs) {
		try {
			const response = await fetch(`${baseUrl}/health`)
			if (response.ok) {
				return
			}
		} catch {
			// Server is still starting.
		}

		await Bun.sleep(100)
	}

	throw new Error(`Server did not become healthy within ${timeoutMs}ms`)
}

export const nativeServer = process.env.PUPLER_TEST_SERVER === "flex"

export class TestServer {
	readonly baseUrl: string
	readonly dbPath: string
	readonly filesPath: string
	readonly process: Bun.Subprocess<"ignore", "pipe", "pipe">
	readonly tempDir: string
	sessionCookie: string

	constructor(server: RunningServer) {
		this.baseUrl = server.baseUrl
		this.dbPath = server.dbPath
		this.filesPath = server.filesPath
		this.process = server.process
		this.tempDir = server.tempDir
		this.sessionCookie = server.sessionCookie
	}

	static async start(options: { publicOrigin?: string; trustedProxyIps?: string; listEditor?: boolean; seed?: (db: Database) => void } = {}): Promise<TestServer> {
		const port = await getFreePort()
		const tempDir = mkdtempSync(join(tmpdir(), "pupler-e2e-"))
		const fixture = join(tempDir, "pupler.sqlite")
		const dbPath = nativeServer ? join(tempDir, "pupler.flexdb") : fixture
		mkdirSync(tempDir, { recursive: true })
		applyTestSchema(fixture)
		const now = new Date().toISOString()
		const passwordHash = await Bun.password.hash("test-password")
		const seedDb = new Database(fixture, { create: true })
		try {
			seedDb.exec("PRAGMA foreign_keys = ON;")
			seedDb
				.query(
					"INSERT INTO users (name, username, email, password_hash, is_admin, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
				)
				.run("Test Admin", "test", null, passwordHash, 1, now, now)
			if (options.listEditor) {
				seedDb.run("INSERT INTO shopping_list_members(shopping_list_id,user_id,role,created_at) VALUES (1,1,'editor',?)", [now])
				seedDb.run("INSERT INTO todo_list_members(todo_list_id,user_id,role,created_at) VALUES (1,1,2,?)", [now])
			}
			options.seed?.(seedDb)
		} finally {
			seedDb.close()
		}

		// Start both implementations from the same migrated data. Native
		// onboarding creates starter memberships that this fixture omits.
		if (nativeServer) {
			const imported = Bun.spawnSync(["dist/pupler-import", fixture, dbPath], { cwd: projectRoot })
			if (imported.exitCode !== 0) {
				rmSync(tempDir, { force: true, recursive: true })
				throw new Error(imported.stderr.toString())
			}
		}
		const command = nativeServer ? ["dist/pupler-flex", String(port), dbPath] : ["bun", "src/main.ts"]
		const child = Bun.spawn(command, {
			cwd: projectRoot,
			env: {
				...process.env,
				...(nativeServer ? { TZ: "UTC", PUPLER_ENCRYPTION_KEY: "", PUPLER_FLEX_JOBS: "" } : {}),
				PUBLIC_ORIGIN: options.publicOrigin,
				TRUSTED_PROXY_IPS: options.trustedProxyIps,
				PORT: String(port),
				BIND_ADDRESS: "127.0.0.1",
				DB_PATH: dbPath,
				PUPLER_DISABLE_JOB_WORKER: "true",
			},
			stdout: "pipe",
			stderr: "pipe",
		})

		const server = new TestServer({
			baseUrl: `http://127.0.0.1:${port}`,
			dbPath,
			filesPath: join(tempDir, "files"),
			process: child,
			tempDir,
			sessionCookie: "",
		})

		try {
			await waitForHealth(server.baseUrl)
			const loginResponse = await fetch(
				`${server.baseUrl}/api/auth/login`,
				{
					method: "POST",
					headers: { "Content-Type": "application/json" },
					body: JSON.stringify({
						username: "test",
						password: "test-password",
					}),
				},
			)
			if (!loginResponse.ok) throw new Error(await loginResponse.text())
			const cookie = loginResponse.headers
				.get("set-cookie")
				?.match(nativeServer ? /pupler_flex_session=[^;]+/ : /pupler_session=[^;]+/)?.[0]
			if (!cookie)
				throw new Error(
					"Test setup did not return a session cookie",
				)
			server.sessionCookie = cookie
			return server
		} catch (error) {
			await server.close()
			const stderr = await new Response(child.stderr).text()
			throw new Error(`${String(error)}\n${stderr}`.trim())
		}
	}

	async close() {
		this.process.kill()
		await this.process.exited
		rmSync(this.tempDir, { force: true, recursive: true })
	}

	async call<TBody = unknown>(
		path: string,
		options: CallOptions = {},
	): Promise<ApiResponse<TBody>> {
		const headers = new Headers(options.headers)
		if (!headers.has("cookie")) headers.set("Cookie", this.sessionCookie)
		let body: BodyInit | undefined

		if (options.body !== undefined) {
			if (
				typeof options.body === "string" ||
				options.body instanceof ArrayBuffer ||
				ArrayBuffer.isView(options.body) ||
				options.body instanceof Blob ||
				options.body instanceof FormData ||
				options.body instanceof URLSearchParams ||
				options.body instanceof ReadableStream
			) {
				body = options.body
			} else {
				if (!headers.has("Content-Type")) {
					headers.set("Content-Type", "application/json")
				}
				body = JSON.stringify(options.body)
			}
		}

		const response = await fetch(`${this.baseUrl}${path}`, {
			...options,
			headers,
			body,
		})
		const contentType = response.headers.get("content-type") ?? ""
		const parsedBody = contentType.includes("application/json")
			? ((await response.json()) as TBody)
			: ((await response.text()) as TBody)

		return { body: parsedBody, response }
	}
}
