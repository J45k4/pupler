INSERT INTO clients (id, name, color, created_at, updated_at)
VALUES (1,'Scheduled','#123456','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

INSERT INTO projects (id, client_id, name, color, created_at, updated_at)
VALUES (1,NULL,'Imported','#123456','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z'),(2,1,'Scheduled project','#123456','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

INSERT INTO time_entries (id, project_id, user_id, started_at, ended_at, created_at, updated_at)
VALUES (1,2,1,'2026-03-16T08:00:00.000Z','2026-03-16T09:00:00.000Z','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

INSERT INTO external_integrations (id, provider, name, config_json, credentials_encrypted_json, created_at, updated_at)
VALUES (1,1,'Fixture','{}','{}','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

INSERT INTO import_schedules (integration_id, type, name, cadence, timezone, params_json, created_at, updated_at)
VALUES (1,1,'Schedule',1,'UTC','{"target_client_id":1}','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

INSERT INTO clockify_project_links (integration_id, project_id, clockify_workspace_id, clockify_project_id, clockify_name, last_seen_at, created_at, updated_at)
VALUES (1,1,'w','p','Imported','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

INSERT INTO clockify_time_entry_links (integration_id, time_entry_id, clockify_workspace_id, clockify_time_entry_id, last_seen_at, created_at, updated_at)
VALUES (1,1,'w','t','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');
