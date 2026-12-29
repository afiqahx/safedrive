CREATE TABLE IF NOT EXISTS password_reset_code (
  resetID BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  userID INT NOT NULL,
  codeHash CHAR(64) NOT NULL,
  createdAt TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  expiresAt DATETIME NOT NULL,
  attemptCount TINYINT UNSIGNED NOT NULL DEFAULT 0,
  usedAt DATETIME DEFAULT NULL,
  PRIMARY KEY (resetID),
  KEY idx_password_reset_code_user_created (userID, createdAt),
  CONSTRAINT fk_password_reset_code_user
    FOREIGN KEY (userID) REFERENCES `user` (`userID`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;