INSERT INTO projects (id, name, color, created_at, updated_at)
VALUES (1,'Source','#123456','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z');

WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 101)
INSERT INTO time_entries (project_id, user_id, description, started_at, ended_at, created_at, updated_at)
SELECT 1, 1, 'Work ' || i, '2026-03-16T08:00:00.000Z', '2026-03-16T09:00:00.000Z', '2026-03-16T08:00:00.000Z', '2026-03-16T08:00:00.000Z' FROM n;
