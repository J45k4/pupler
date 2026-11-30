CREATE TABLE "time_quick_actions" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "user_id" INTEGER NOT NULL,
    "project_id" INTEGER,
    "description" TEXT NOT NULL,
    CONSTRAINT "time_quick_actions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "time_quick_actions_project_id_fkey" FOREIGN KEY ("project_id") REFERENCES "projects" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE UNIQUE INDEX "time_quick_actions_user_project_description_key" ON "time_quick_actions" ("user_id", COALESCE("project_id", 0), "description");
CREATE INDEX "idx_time_quick_actions_project_id" ON "time_quick_actions" ("project_id");
