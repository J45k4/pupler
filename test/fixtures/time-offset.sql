INSERT INTO projects (id, name, color, created_at, updated_at)
VALUES (1,'Imported','#123456','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

INSERT INTO time_entries (id, project_id, user_id, started_at, ended_at, created_at, updated_at)
VALUES (1,1,1,'2026-03-16T15:00:00+07:00','2026-03-16T16:00:00+07:00','2026-03-16T08:00:00.000Z','2099-12-31T23:59:59.000Z');
