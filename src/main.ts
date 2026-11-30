import * as routes from "./api"
import { createApiRoutes } from "./api/route-map"
import { resolvePuplerVersion, versionPayload } from "./config"
import { dbPath, filesPath, initializeDatabase } from "./db"
import { oauthRoute, oauthRegistrationRoute, connectionsRoute } from "./oauth/routes"
import { mcpRoute } from "./mcp/server"
import { cleanupUploads, uploadRoute } from "./mcp/uploads"
import { offlineSyncRoute } from "./api/offline"
import { compressedAssetRoutes } from "./web/static-assets"

import reactIndex from "./react/index.html"
import offlineWorker from "./web/offline-worker.js" with { type: "text" }
const offlineWorkerSource = offlineWorker as unknown as string

import faviconPath from "./web/favicon.png" with { type: "file" }
const favicon = Bun.file(faviconPath)
const assetRoutes = await compressedAssetRoutes(reactIndex)

for (const bundle of [reactIndex]) {
	for (const file of bundle.files ?? []) {
		if (file.loader === "html") file.headers["cache-control"] = "no-store"
	}
}
const indexFile = reactIndex.files?.find(file => file.loader === "html")
const frontend = indexFile ? new Response(Bun.file(indexFile.path), { headers: indexFile.headers }) : reactIndex

const version = resolvePuplerVersion()
const development = process.env.NODE_ENV !== "production"
const envPort = process.env.PORT
	? Number.parseInt(process.env.PORT, 10)
	: undefined
const port = Number.isFinite(envPort) ? envPort : 5995
const database = initializeDatabase()
setInterval(() => { void cleanupUploads().catch(() => console.error("MCP upload cleanup failed")) }, 60_000).unref()

if (process.env.PUPLER_DISABLE_JOB_WORKER !== "true") {
	void routes.startJobWorker(database)
}

const apiRoutes = createApiRoutes({
	public: {
		"/api/auth/login": routes.authLoginRoute,
		"/api/auth/logout": routes.authLogoutRoute,
		"/api/auth/session": routes.authSessionRoute,
		"/api/auth/passkey/options": routes.passkeyLoginOptionsRoute,
		"/api/auth/passkey/verify": routes.passkeyLoginVerifyRoute,
		"/api/auth/invites/:token": routes.inviteDetailRoute,
		"/api/auth/invites/:token/options": routes.inviteRegistrationOptionsRoute,
		"/api/auth/invites/:token/verify": routes.inviteRegistrationVerifyRoute,
	},
	authenticated: {
		"/api/offline/sync": offlineSyncRoute,
		"/api/auth/connections": connectionsRoute,
		"/api/auth/connections/:id": connectionsRoute,
		"/api/auth/api-keys": routes.apiKeysCollectionRoute,
		"/api/auth/api-keys/:id": routes.apiKeyDetailRoute,
		"/api/auth/password": routes.authPasswordRoute,
		"/api/auth/passkeys": routes.passkeysCollectionRoute,
		"/api/auth/passkeys/options": routes.passkeyRegistrationOptionsRoute,
		"/api/auth/passkeys/:id": routes.passkeyDetailRoute,
		"/api/external-integrations": routes.externalIntegrationsCollectionRoute(database),
		"/api/external-integrations/clockify": routes.clockifyIntegrationRoute(database),
		"/api/external-integrations/:id/clockify-options": routes.clockifyIntegrationOptionsRoute(database),
		"/api/external-integrations/:id": routes.externalIntegrationDetailRoute(database),
		"/api/import-schedules": routes.importSchedulesCollectionRoute(database),
		"/api/import-schedules/:id/run": routes.importScheduleRunRoute(database),
		"/api/import-schedules/:id": routes.importScheduleDetailRoute(database),
		"/api/jobs": routes.jobsCollectionRoute(database),
		"/api/jobs/events": routes.jobEventsRoute(database),
		"/api/jobs/:id": routes.jobDetailRoute(database),
		"/api/groups": routes.groupsCollectionRoute,
		"/api/groups/:id": routes.groupDetailRoute,
		"/api/ingredients": routes.ingredientsCollectionRoute,
		"/api/ingredients/:id": routes.ingredientDetailRoute,
		"/api/products": routes.productsCollectionRoute,
		"/api/product-stats": routes.productStatsRoute,
		"/api/products/:id": routes.productDetailRoute,
		"/api/products/:id/picture": routes.productPictureRoute,
		"/api/product-links": routes.productLinksCollectionRoute,
		"/api/product-links/:id": routes.productLinkDetailRoute,
		"/api/receipts": routes.receiptsCollectionRoute,
		"/api/receipts/:id": routes.receiptDetailRoute,
		"/api/receipts/:id/picture": routes.receiptPictureRoute,
		"/api/receipt-items": routes.receiptItemsCollectionRoute,
		"/api/receipt-items/:id": routes.receiptItemDetailRoute,
		"/api/inventory-containers": routes.inventoryContainersCollectionRoute,
		"/api/inventory-containers/:id": routes.inventoryContainerDetailRoute,
		"/api/inventory-items": routes.inventoryItemsCollectionRoute,
		"/api/inventory-items/:id/pictures":
			routes.inventoryItemImagesCollectionRoute,
		"/api/inventory-items/:id/pictures/:pictureId":
			routes.inventoryItemImageDetailRoute,
		"/api/inventory-items/:id": routes.inventoryItemDetailRoute,
		"/api/recipes": routes.recipesCollectionRoute,
		"/api/recipes/:id": routes.recipeDetailRoute,
		"/api/recipes/:id/pictures": routes.recipeImagesCollectionRoute,
		"/api/recipes/:id/pictures/:pictureId": routes.recipeImageDetailRoute,
		"/api/recipe-ingredients": routes.recipeIngredientsCollectionRoute,
		"/api/recipe-ingredients/:id": routes.recipeIngredientDetailRoute,
		"/api/meal-plan-items": routes.mealPlanItemsCollectionRoute,
		"/api/meal-plan-items/:id": routes.mealPlanItemDetailRoute,
		"/api/shopping-list-items": routes.shoppingListItemsCollectionRoute,
		"/api/shopping-list-items/:id": routes.shoppingListItemDetailRoute,
		"/api/shopping-lists": routes.shoppingListsCollectionRoute,
		"/api/shopping-lists/:id": routes.shoppingListDetailRoute,
		"/api/shopping-lists/:id/members": routes.shoppingListMembersCollectionRoute,
		"/api/shopping-lists/:id/members/:userId": routes.shoppingListMemberDetailRoute,
		"/api/location-points": routes.locationPointsCollectionRoute,
		"/api/location-points/:id": routes.locationPointDetailRoute,
		"/api/tracks": routes.tracksCollectionRoute,
		"/api/tracks/:id": routes.trackDetailRoute,
		"/api/locations": routes.locationsCollectionRoute,
		"/api/locations/:id": routes.locationDetailRoute,
		"/api/todo-lists": routes.todoListsCollectionRoute,
		"/api/todo-lists/:id": routes.todoListDetailRoute,
		"/api/todo-lists/:id/members": routes.todoListMembersCollectionRoute,
		"/api/todo-lists/:id/members/:userId": routes.todoListMemberDetailRoute,
		"/api/todos": routes.todosCollectionRoute,
		"/api/todos/:id": routes.todoDetailRoute,
		"/api/clients": routes.clientsCollectionRoute,
		"/api/clients/:id": routes.clientDetailRoute,
		"/api/projects": routes.projectsCollectionRoute,
		"/api/projects/:id/merge": routes.projectMergeRoute,
		"/api/projects/:id": routes.projectDetailRoute,
		"/api/time-entries": routes.timeEntriesCollectionRoute,
		"/api/time-entries/start": routes.timeEntryStartRoute,
		"/api/time-entries/:id/stop": routes.timeEntryStopRoute,
		"/api/time-entries/:id": routes.timeEntryDetailRoute,
		"/api/time-quick-actions": routes.timeQuickActionsRoute,
		"/api/time-report": routes.timeReportRoute,
		"/api/spending": routes.spendingRoute,
		"/version": () => Response.json(versionPayload()),
	},
	admin: {
		"/api/update": routes.updateStatusRoute,
		"/api/users": routes.usersCollectionRoute,
		"/api/users/:id/invite": routes.userInviteRoute,
		"/api/users/:id/passkeys": routes.userPasskeysCollectionRoute,
		"/api/users/:id/passkeys/:passkeyId": routes.userPasskeyDetailRoute,
		"/api/users/:id": routes.userDetailRoute,
	},
})

const instance = Bun.serve({
	port,
	hostname: process.env.BIND_ADDRESS ?? "0.0.0.0",
	development: development && {
		hmr: true,
		console: true,
	},
	routes: {
		...apiRoutes,
		...assetRoutes,
		"/.well-known/oauth-protected-resource": oauthRoute,
		"/.well-known/oauth-protected-resource/mcp": oauthRoute,
		"/.well-known/oauth-authorization-server": oauthRoute,
		"/oauth/authorize": oauthRoute,
		"/oauth/register": (req, server) => oauthRegistrationRoute(req, server.requestIP(req)?.address ?? null),
		"/oauth/token": oauthRoute,
		"/oauth/revoke": oauthRoute,
		"/mcp": mcpRoute,
		"/mcp/uploads/:token": uploadRoute,
		"/health": new Response("ok"),
		"/service-worker.js": new Response(offlineWorkerSource.replace("__PUPLER_SHELL_VERSION__", Bun.hash(JSON.stringify(reactIndex.files ?? [])).toString(16)).replace("__PUPLER_ENVIRONMENT__", development ? "development" : "production"), { headers: { "Content-Type": "text/javascript; charset=utf-8", "Cache-Control": "no-cache", "Service-Worker-Allowed": "/" } }),
		"/favicon.png": new Response(favicon, {
			headers: { "Content-Type": "image/png" },
		}),
		"/api/*": Response.json({ error: "Route not found" }, { status: 404 }),
		"/*": frontend,
	},
})

console.log(
	`Pupler ${version} listening on ${instance.url} using ${dbPath} with files at ${filesPath}`,
)
