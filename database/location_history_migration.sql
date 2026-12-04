-- Adds the location history table without replacing existing SafeDrive data.
-- Run once after selecting the safedrive schema in MySQL Workbench.
CREATE TABLE IF NOT EXISTS `location_history` (
  `historyID` INT NOT NULL AUTO_INCREMENT,
  `userID` INT NOT NULL,
  `tripID` INT DEFAULT NULL,
  `latitude` DECIMAL(10,7) NOT NULL,
  `longitude` DECIMAL(10,7) NOT NULL,
  `locationName` VARCHAR(255) DEFAULT NULL,
  `speedKmh` DECIMAL(6,2) DEFAULT '0.00',
  `recordedAt` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`historyID`),
  KEY `idx_location_history_user_recorded` (`userID`,`recordedAt`),
  KEY `fk_location_history_trip` (`tripID`),
  CONSTRAINT `fk_location_history_trip` FOREIGN KEY (`tripID`)
    REFERENCES `trip_session` (`tripID`) ON DELETE SET NULL,
  CONSTRAINT `fk_location_history_user` FOREIGN KEY (`userID`)
    REFERENCES `user` (`userID`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
