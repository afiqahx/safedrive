-- Adds independently managed emergency contacts for each SafeDrive user.
-- Run once against the safedrive database. Existing rows are not changed.
CREATE TABLE IF NOT EXISTS emergency_contact (
  contactID INT NOT NULL AUTO_INCREMENT,
  userID INT NOT NULL,
  name VARCHAR(100) NOT NULL,
  relationship VARCHAR(60) DEFAULT NULL,
  phone VARCHAR(30) NOT NULL,
  createdAt TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (contactID),
  KEY idx_emergency_contact_user (userID),
  CONSTRAINT fk_emergency_contact_user
    FOREIGN KEY (userID) REFERENCES `user` (userID) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
