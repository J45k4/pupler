import { z } from "zod"
import { HttpError, utcNow } from "../api/core"
import { requireTodoListMember } from "../api/todo-lists"
import { TodoStatus } from "../api/todos"
import { db } from "../db"
import type { Prisma } from "../generated/prisma/client"
import { transaction, type McpIdentity, type Scope } from "../oauth/core"
import { TodoListRole } from "../todo-list-role"
import { idSchema } from "./receipts"

type Register = <S extends z.ZodType>(name: string, description: string, scope: Scope | null, schema: S, handler: (args: z.output<S>) => Promise<unknown>, image?: boolean, destructive?: boolean) => void
type Client = Prisma.TransactionClient | typeof db.client
const page = { limit: z.number().int().min(1).max(100).default(30), before_id: idSchema.optional() }
const timestamp = z.iso.datetime({ offset: true })
const roleSchema = z.enum(["viewer", "editor"])
const statusSchema = z.enum(["open", "done", "archived"])
const roleToDb = (value: "viewer" | "editor") => value === "editor" ? TodoListRole.Editor : TodoListRole.Viewer
const roleFromDb = (value: number) => value === TodoListRole.Editor ? "editor" : "viewer"
const statusToDb = (value: "open" | "done" | "archived") => value === "open" ? TodoStatus.Open : value === "done" ? TodoStatus.Done : TodoStatus.Archived
const statusFromDb = (value: number) => value === TodoStatus.Done ? "done" : value === TodoStatus.Archived ? "archived" : "open"
const todoFields = { title: z.string().trim().min(1).max(300), notes: z.string().max(2000).nullable(), due_at: timestamp.nullable(), status: statusSchema, completed_at: timestamp.nullable() }
const memberSelect = { user_id: true, role: true, created_at: true, user: { select: { id: true, name: true, username: true } } } as const
const formatTodo = <T extends { status: number }>(todo: T) => ({ ...todo, status: statusFromDb(todo.status) })

export const registerTodoTools = (register: Register, identity: McpIdentity) => {
	const userId = identity.user_id
	const canRead = identity.scope.split(" ").includes("todos:read")
	const requireList = (listId: number, write = false, client: Client = db.client) => requireTodoListMember({ ...db, client }, userId, listId, write)
	const listDetail = async (listId: number, client: Client = db.client) => {
		const list = await client.todoList.findUnique({ where: { id: listId }, include: { members: { select: memberSelect, orderBy: { user_id: "asc" } } } })
		if (!list) return null
		return { ...list, members: list.members.map(member => ({ ...member, role: roleFromDb(member.role) })) }
	}
	const requireTodo = async (todoId: number, write = false, client: Client = db.client) => {
		const todo = await client.todo.findUnique({ where: { id: todoId } })
		if (!todo) throw new HttpError(404, "Todo not found")
		const member = await client.todoListMember.findUnique({ where: { todo_list_id_user_id: { todo_list_id: todo.todo_list_id, user_id: userId } } })
		if (!member) throw new HttpError(404, "Todo not found")
		if (write && member.role !== TodoListRole.Editor) throw new HttpError(403, "Editor access required")
		return todo
	}

	register("list_todo_lists", "List the connected user's todo lists, including their role and personal hidden status. Includes hidden lists by default; set hidden to filter visible or hidden lists. Use next_before_id for the next page.", "todos:read", z.object({ ...page, hidden: z.boolean().optional() }).strict(), async input => {
		return transaction(async tx => {
			const rows = await tx.todoList.findMany({ where: { members: { some: { user_id: userId, ...(input.hidden === undefined ? {} : { hidden: input.hidden }) } }, ...(input.before_id ? { id: { lt: input.before_id } } : {}) }, orderBy: { id: "desc" }, take: input.limit + 1, include: { members: { where: { user_id: userId }, select: { role: true, hidden: true } } } })
			return { todo_lists: rows.slice(0, input.limit).map(({ members, ...list }) => ({ ...list, role: roleFromDb(members[0]?.role ?? TodoListRole.Viewer), hidden: members[0]?.hidden ?? false })), next_before_id: rows.length > input.limit ? rows[input.limit - 1]!.id : null }
		})
	})
	register("get_todo_list", "Get one accessible todo list and its members.", "todos:read", z.object({ list_id: idSchema }).strict(), async ({ list_id }) => {
		return transaction(async tx => {
			const list = await tx.todoList.findFirst({ where: { id: list_id, members: { some: { user_id: userId } } }, include: { members: { select: { ...memberSelect, hidden: true }, orderBy: { user_id: "asc" } } } })
			if (!list) throw new HttpError(404, "Todo list not found")
			const self = list.members.find(member => member.user_id === userId)
			if (!self) throw new HttpError(404, "Todo list not found")
			return { ...list, members: list.members.map(({ hidden: _hidden, ...member }) => ({ ...member, role: roleFromDb(member.role) })), role: roleFromDb(self.role), hidden: self.hidden }
		})
	})
	register("create_todo_list", "Create a todo list with the connected user as an editor.", "todos:write", z.object({ name: z.string().trim().min(1).max(300) }).strict(), async ({ name }) => {
		const now = utcNow()
		const list = await db.client.todoList.create({ data: { name, created_at: now, updated_at: now, members: { create: { user_id: userId, role: TodoListRole.Editor, created_at: now } } } })
		return { ...list, role: "editor", hidden: false }
	})
	register("rename_todo_list", "Rename a todo list. Editor access is required.", "todos:write", z.object({ list_id: idSchema, name: z.string().trim().min(1).max(300) }).strict(), async ({ list_id, name }) => {
		return transaction(async tx => {
			await requireList(list_id, true, tx)
			const updated = await tx.todoList.update({ where: { id: list_id }, data: { name, updated_at: utcNow() } })
			return canRead ? listDetail(list_id, tx) : { id: updated.id, name: updated.name, updated_at: updated.updated_at }
		})
	})
	register("set_todo_list_visibility", "Hide or show a todo list for the connected user only. Set hidden to true to hide it, or false to show it again. Viewer or editor membership is sufficient; other members and todos are unaffected.", "todos:write", z.object({ list_id: idSchema, hidden: z.boolean() }).strict(), async ({ list_id, hidden }) => {
		return transaction(async tx => {
			await requireList(list_id, false, tx)
			const member = await tx.todoListMember.update({ where: { todo_list_id_user_id: { todo_list_id: list_id, user_id: userId } }, data: { hidden } })
			return canRead ? { ...await listDetail(list_id, tx), role: roleFromDb(member.role), hidden: member.hidden } : { id: list_id, role: roleFromDb(member.role), hidden: member.hidden }
		})
	})
	register("delete_todo_list", "Permanently delete a todo list and its todos. Editor access is required.", "todos:write", z.object({ list_id: idSchema }).strict(), async ({ list_id }) => {
		await transaction(async tx => {
			await requireList(list_id, true, tx)
			await tx.todo.deleteMany({ where: { todo_list_id: list_id } })
			await tx.todoList.delete({ where: { id: list_id } })
		})
		return { success: true }
	}, false, true)
	register("list_todos", "List todos across accessible todo lists or within a specific list_id. Open todos are shown by default; set status to done, archived or all to include other statuses. Filter by query, due_after or due_before (ISO 8601 with an offset). Use next_before_id for the next page.", "todos:read", z.object({ ...page, list_id: idSchema.optional(), status: z.enum(["open", "done", "archived", "all"]).default("open"), query: z.string().max(300).default(""), due_after: timestamp.optional(), due_before: timestamp.optional() }).strict(), async input => {
		return transaction(async tx => {
			if (input.list_id !== undefined) await requireList(input.list_id, false, tx)
			const hasDueFilter = Boolean(input.due_after || input.due_before)
			const dueAfterMs = input.due_after ? Date.parse(input.due_after) : null
			const dueBeforeMs = input.due_before ? Date.parse(input.due_before) : null
			const baseWhere = { todo_list: { members: { some: { user_id: userId } } }, ...(input.list_id !== undefined ? { todo_list_id: input.list_id } : {}), ...(input.status === "all" ? {} : { status: statusToDb(input.status) }), ...(input.query ? { title: { contains: input.query } } : {}), ...(hasDueFilter ? { due_at: { not: null } } : {}) }
			const matched = []
			if (hasDueFilter) {
				const batchSize = Math.min(200, Math.max(input.limit + 1, 50))
				let cursor = input.before_id
				while (matched.length <= input.limit) {
					const batch = await tx.todo.findMany({ where: { ...baseWhere, ...(cursor ? { id: { lt: cursor } } : {}) }, orderBy: { id: "desc" }, take: batchSize })
					for (const todo of batch) {
						if (todo.due_at === null) continue
						const dueMs = Date.parse(todo.due_at)
						if ((dueAfterMs === null || dueMs >= dueAfterMs) && (dueBeforeMs === null || dueMs <= dueBeforeMs)) {
							matched.push(todo)
							if (matched.length > input.limit) break
						}
					}
					if (batch.length < batchSize) break
					cursor = batch[batch.length - 1]!.id
				}
			} else {
				matched.push(...await tx.todo.findMany({ where: { ...baseWhere, ...(input.before_id ? { id: { lt: input.before_id } } : {}) }, orderBy: { id: "desc" }, take: input.limit + 1 }))
			}
			const pageRows = matched.slice(0, input.limit)
			return { todos: pageRows.map(formatTodo), next_before_id: matched.length > input.limit ? pageRows[input.limit - 1]!.id : null }
		})
	})
	register("get_todo", "Get one todo from an accessible todo list.", "todos:read", z.object({ todo_id: idSchema }).strict(), async ({ todo_id }) => {
		const todo = await db.client.todo.findFirst({ where: { id: todo_id, todo_list: { members: { some: { user_id: userId } } } } })
		if (!todo) throw new HttpError(404, "Todo not found")
		return formatTodo(todo)
	})
	register("create_todo", "Add a todo to a todo list. Editor access is required. Timestamps are ISO 8601 with an offset.", "todos:write", z.object({ list_id: idSchema, title: todoFields.title, notes: todoFields.notes.optional(), due_at: todoFields.due_at.optional(), status: statusSchema.default("open"), completed_at: todoFields.completed_at.optional() }).strict(), async input => {
		return transaction(async tx => {
			await requireList(input.list_id, true, tx)
			const now = utcNow()
			const created = await tx.todo.create({ data: { todo_list_id: input.list_id, title: input.title, notes: input.notes ?? null, due_at: input.due_at ?? null, status: statusToDb(input.status), completed_at: input.completed_at !== undefined ? input.completed_at : input.status === "done" ? now : null, created_at: now, updated_at: now } })
			return formatTodo(created)
		})
	})
	register("update_todo", "Edit a todo, including completing, reopening or archiving it. Setting status to done sets completed_at when transitioning to done (preserving an existing completion time if already done unless completed_at is provided); setting status to open clears completed_at unless provided; archiving preserves completed_at. Editor access is required.", "todos:write", z.object({ todo_id: idSchema, changes: z.object(todoFields).partial().strict().refine(value => Object.keys(value).length > 0, "Provide changes") }).strict(), async ({ todo_id, changes }) => {
		return transaction(async tx => {
			const existing = await requireTodo(todo_id, true, tx)
			const now = utcNow()
			const { status, completed_at, ...rest } = changes
			const autoCompletedAt = completed_at !== undefined ? undefined
				: status === "done" ? (existing.status !== TodoStatus.Done || existing.completed_at === null ? now : undefined)
				: status === "open" ? (existing.completed_at !== null ? null : undefined)
				: undefined
			const completedAtUpdate = completed_at !== undefined ? { completed_at } : autoCompletedAt !== undefined ? { completed_at: autoCompletedAt } : {}
			const updated = await tx.todo.update({ where: { id: todo_id }, data: { ...rest, ...(status !== undefined ? { status: statusToDb(status) } : {}), ...completedAtUpdate, updated_at: now } })
			if (!canRead) return { id: updated.id, updated_at: updated.updated_at, ...changes }
			return formatTodo(updated)
		})
	})
	register("delete_todo", "Permanently delete a todo. Prefer update_todo with status archived to preserve history. Editor access is required.", "todos:write", z.object({ todo_id: idSchema }).strict(), async ({ todo_id }) => {
		await transaction(async tx => {
			await requireTodo(todo_id, true, tx)
			await tx.todo.delete({ where: { id: todo_id } })
		})
		return { success: true }
	}, false, true)
	register("list_todo_list_members", "List people who can access a todo list and their viewer or editor roles.", "todos:read", z.object({ list_id: idSchema }).strict(), async ({ list_id }) => {
		return transaction(async tx => {
			const list = await tx.todoList.findFirst({ where: { id: list_id, members: { some: { user_id: userId } } }, include: { members: { select: memberSelect, orderBy: { user_id: "asc" } } } })
			if (!list) throw new HttpError(404, "Todo list not found")
			return { members: list.members.map(member => ({ ...member, role: roleFromDb(member.role) })) }
		})
	})
	register("share_todo_list", "Give an existing Pupler user viewer or editor access to a todo list. Editor access is required.", "todos:write", z.object({ list_id: idSchema, username: z.string().trim().min(1).max(300), role: roleSchema }).strict(), async ({ list_id, username, role }) => {
		return transaction(async tx => {
			await requireList(list_id, true, tx)
			const recipient = await tx.user.findUnique({ where: { username }, select: { id: true } })
			if (!recipient) throw new HttpError(404, "User not found")
			const where = { todo_list_id_user_id: { todo_list_id: list_id, user_id: recipient.id } }
			if (await tx.todoListMember.findUnique({ where })) throw new HttpError(409, "User already has access")
			try {
				await tx.todoListMember.create({ data: { todo_list_id: list_id, user_id: recipient.id, role: roleToDb(role), created_at: utcNow() } })
			} catch (error) {
				if (error instanceof Error && "code" in error && error.code === "P2002") throw new HttpError(409, "User already has access")
				throw error
			}
			return canRead ? listDetail(list_id, tx) : { list_id, user_id: recipient.id, role }
		})
	})
	register("set_todo_list_member_role", "Change another member's viewer or editor role on a todo list. Editor access is required.", "todos:write", z.object({ list_id: idSchema, user_id: idSchema, role: roleSchema }).strict(), async ({ list_id, user_id, role }) => {
		return transaction(async tx => {
			await requireList(list_id, true, tx)
			if (user_id === userId) throw new HttpError(400, "You cannot change your own access")
			const where = { todo_list_id_user_id: { todo_list_id: list_id, user_id } }
			if (!await tx.todoListMember.findUnique({ where })) throw new HttpError(404, "Member not found")
			await tx.todoListMember.update({ where, data: { role: roleToDb(role) } })
			if (role !== "editor" && await tx.todoListMember.count({ where: { todo_list_id: list_id, role: TodoListRole.Editor } }) < 1) throw new HttpError(409, "Todo list must keep at least one editor")
			return canRead ? listDetail(list_id, tx) : { list_id, user_id, role }
		})
	})
	register("remove_todo_list_member", "Revoke another member's access to a todo list. Editor access is required.", "todos:write", z.object({ list_id: idSchema, user_id: idSchema }).strict(), async ({ list_id, user_id }) => {
		return transaction(async tx => {
			await requireList(list_id, true, tx)
			if (user_id === userId) throw new HttpError(400, "You cannot change your own access")
			const where = { todo_list_id_user_id: { todo_list_id: list_id, user_id } }
			if (!await tx.todoListMember.findUnique({ where })) throw new HttpError(404, "Member not found")
			await tx.todoListMember.delete({ where })
			if (await tx.todoListMember.count({ where: { todo_list_id: list_id, role: TodoListRole.Editor } }) < 1) throw new HttpError(409, "Todo list must keep at least one editor")
			return { success: true }
		})
	}, false, true)
}
