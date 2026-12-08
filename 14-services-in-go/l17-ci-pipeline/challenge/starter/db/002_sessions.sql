-- 002: server-side session storage, in the shape the scs MySQL store reads
-- and writes. Run as an administrator.
USE notebin;

CREATE TABLE IF NOT EXISTS sessions (
    token  CHAR(43) PRIMARY KEY,
    data   BLOB NOT NULL,
    expiry TIMESTAMP(6) NOT NULL,
    INDEX idx_sessions_expiry (expiry)
);
