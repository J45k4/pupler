INSERT INTO projects (id, name, color, created_at, updated_at)
VALUES (1,'Scale','#123456','2026-03-01T00:00:00.000Z','2026-03-01T00:00:00.000Z');

WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<49999)
INSERT INTO time_entries (project_id,user_id,description,started_at,ended_at,created_at,updated_at)
SELECT 1,1,'row'||(i%10),strftime('%Y-%m-%dT%H:%M:%fZ','2026-03-01T00:00:00.000Z', '+'||(i*50)||' seconds'),
	strftime('%Y-%m-%dT%H:%M:%fZ','2026-03-01T00:00:00.000Z', '+'||(i*50+20)||' seconds'),'2026-03-01T00:00:00.000Z','2026-03-01T00:00:00.000Z' FROM n;
