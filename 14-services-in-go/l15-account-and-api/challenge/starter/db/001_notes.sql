-- 001: the notebin database, the notes table and a few starter notes.
-- Run as an administrator; the app's own account can't create tables.

CREATE DATABASE IF NOT EXISTS notebin CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;

USE notebin;

CREATE TABLE IF NOT EXISTS notes (
    id      INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    title   VARCHAR(100) NOT NULL,
    body    TEXT NOT NULL,
    created DATETIME NOT NULL,
    expires DATETIME NOT NULL,
    INDEX idx_notes_created (created)
);

INSERT INTO notes (title, body, created, expires) VALUES
('Before you page someone',
 'Check the dashboard link in the alert first.\nHalf of all pages are answered by the graph it already points at.',
 UTC_TIMESTAMP(), DATE_ADD(UTC_TIMESTAMP(), INTERVAL 365 DAY)),
('Who is holding port 8080?',
 'ss -ltnp ''sport = :8080''\nThe process name and PID are in the last column.',
 UTC_TIMESTAMP(), DATE_ADD(UTC_TIMESTAMP(), INTERVAL 365 DAY)),
('Rollback first, debug second',
 'If the last deploy is the only thing that changed, roll it back now.\nRead the logs once users are happy again.',
 UTC_TIMESTAMP(), DATE_ADD(UTC_TIMESTAMP(), INTERVAL 7 DAY));
