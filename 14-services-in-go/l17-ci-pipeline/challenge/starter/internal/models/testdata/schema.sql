CREATE TABLE notes (
    id      INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    title   VARCHAR(100) NOT NULL,
    body    TEXT NOT NULL,
    created DATETIME NOT NULL,
    expires DATETIME NOT NULL,
    INDEX idx_notes_created (created)
);

CREATE TABLE users (
    id              INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    name            VARCHAR(255) NOT NULL,
    email           VARCHAR(255) NOT NULL,
    hashed_password CHAR(60) NOT NULL,
    created         DATETIME NOT NULL,
    CONSTRAINT uq_users_email UNIQUE (email)
);

INSERT INTO notes (title, body, created, expires) VALUES
('live note', 'still here', UTC_TIMESTAMP(), DATE_ADD(UTC_TIMESTAMP(), INTERVAL 1 DAY)),
('expired note', 'gone', DATE_SUB(UTC_TIMESTAMP(), INTERVAL 2 DAY), DATE_SUB(UTC_TIMESTAMP(), INTERVAL 1 DAY));
