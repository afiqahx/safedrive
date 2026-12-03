-- SafeDrive family circle and live location migration.
-- Run once against the safedrive database after confirming usernames are unique.

ALTER TABLE `user`
  ADD UNIQUE KEY `idx_username` (`username`);

CREATE TABLE IF NOT EXISTS `family_circle` (
  `circleID` INT AUTO_INCREMENT PRIMARY KEY,
  `parentUserID` INT NOT NULL,
  `memberUserID` INT NOT NULL,
  `relationshipLabel` VARCHAR(50) DEFAULT 'Family',
  `status` ENUM('Pending', 'Active', 'Paused') DEFAULT 'Active',
  `createdAt` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  UNIQUE KEY `uq_family_parent_member` (`parentUserID`, `memberUserID`),
  CONSTRAINT `fk_family_parent` FOREIGN KEY (`parentUserID`)
    REFERENCES `user` (`userID`) ON DELETE CASCADE,
  CONSTRAINT `fk_family_member` FOREIGN KEY (`memberUserID`)
    REFERENCES `user` (`userID`) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS `live_location` (
  `locationID` INT AUTO_INCREMENT PRIMARY KEY,
  `userID` INT NOT NULL,
  `tripID` INT NULL,
  `latitude` DECIMAL(10, 7) NOT NULL,
  `longitude` DECIMAL(10, 7) NOT NULL,
  `locationName` VARCHAR(255) DEFAULT NULL,
  `speedKmh` DECIMAL(6, 2) DEFAULT 0.00,
  `driverStatus` ENUM('Alert Active', 'Attentive', 'Rest Stop', 'Offline') DEFAULT 'Attentive',
  `isSharing` TINYINT(1) DEFAULT 1,
  `recordedAt` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updatedAt` TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  UNIQUE KEY `uq_live_location_user` (`userID`),
  INDEX `idx_live_location_user_recorded` (`userID`, `recordedAt`),
  CONSTRAINT `fk_live_location_user` FOREIGN KEY (`userID`)
    REFERENCES `user` (`userID`) ON DELETE CASCADE,
  CONSTRAINT `fk_live_location_trip` FOREIGN KEY (`tripID`)
    REFERENCES `trip_session` (`tripID`) ON DELETE SET NULL
);

CREATE TABLE IF NOT EXISTS `location_history` (
  `historyID` INT AUTO_INCREMENT PRIMARY KEY,
  `userID` INT NOT NULL,
  `tripID` INT NULL,
  `latitude` DECIMAL(10, 7) NOT NULL,
  `longitude` DECIMAL(10, 7) NOT NULL,
  `locationName` VARCHAR(255) DEFAULT NULL,
  `speedKmh` DECIMAL(6, 2) DEFAULT 0.00,
  `recordedAt` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  INDEX `idx_location_history_user_recorded` (`userID`, `recordedAt`),
  CONSTRAINT `fk_location_history_user` FOREIGN KEY (`userID`)
    REFERENCES `user` (`userID`) ON DELETE CASCADE,
  CONSTRAINT `fk_location_history_trip` FOREIGN KEY (`tripID`)
    REFERENCES `trip_session` (`tripID`) ON DELETE SET NULL
);
