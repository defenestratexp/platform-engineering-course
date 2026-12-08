-- 003: accounts. Run as an administrator.
USE notebin;

CREATE TABLE IF NOT EXISTS users (
    id              INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    name            VARCHAR(255) NOT NULL,
    email           VARCHAR(255) NOT NULL,
    hashed_password CHAR(60) NOT NULL,
    created         DATETIME NOT NULL,
    CONSTRAINT uq_users_email UNIQUE (email)
);
