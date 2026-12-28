WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<2001)
INSERT INTO projects (id, name, color, created_at, updated_at)
SELECT i,'Project '||i,'#123456','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z' FROM n;

INSERT INTO time_entries (project_id,user_id,started_at,ended_at,created_at,updated_at)
SELECT id,1,'2026-03-16T08:00:00.000Z','2026-03-16T09:00:00.000Z','2026-03-16T08:00:00.000Z','2026-03-16T08:00:00.000Z' FROM projects ORDER BY id;
