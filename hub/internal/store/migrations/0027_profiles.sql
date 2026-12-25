-- A terminal's profile: which set of CLI logins on the host it runs with ('' = the default login).
ALTER TABLE terminals ADD COLUMN profile TEXT NOT NULL DEFAULT '';
-- The profiles each host has, as JSON: [{"name":"work","claude":"a@b","codex":"c@d"}].
ALTER TABLE agent_places ADD COLUMN profiles TEXT NOT NULL DEFAULT '[]';
