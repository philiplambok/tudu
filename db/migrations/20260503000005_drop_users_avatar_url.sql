-- IF EXISTS / IF NOT EXISTS because 20260503000002_create_users.sql was edited
-- after this migration was written (commit 5ea246e) to drop avatar_url from the
-- CREATE TABLE. Databases created before that edit have the column and need it
-- dropped; databases created from the current migration set never had it. Both
-- have to replay cleanly.
-- +goose Up
ALTER TABLE users DROP COLUMN IF EXISTS avatar_url;

-- +goose Down
ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_url TEXT NOT NULL DEFAULT '';
