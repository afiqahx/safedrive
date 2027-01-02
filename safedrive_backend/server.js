const crypto = require('crypto');
const multer = require('multer');
const path = require('path');
const fs = require('fs');
const express = require('express');
const { promisify } = require('util');
const cors = require('cors');
const db = require('./db');
const LOCATION_HISTORY_SAMPLE_MINUTES = 5;
const LOCATION_HISTORY_RETENTION_DAYS = 30;
const mysql = require('mysql2');
const app = express();
const dbAsync = db.promise();
const scryptAsync = promisify(crypto.scrypt);
const PASSWORD_HASH_PREFIX = 'scrypt$';
async function hashPassword(password) {
  const salt = crypto.randomBytes(16);
  const derivedKey = await scryptAsync(password, salt, 64);
  return `${PASSWORD_HASH_PREFIX}${salt.toString('hex')}$${derivedKey.toString('hex')}`;
}

async function verifyPassword(storedPassword, providedPassword) {
  if (!storedPassword.startsWith(PASSWORD_HASH_PREFIX)) {
    return storedPassword === providedPassword;
  }

  const [, saltHex, keyHex] = storedPassword.split('$');
  if (!saltHex || !keyHex) return false;
  const expectedKey = Buffer.from(keyHex, 'hex');
  const actualKey = Buffer.from(
    await scryptAsync(providedPassword, Buffer.from(saltHex, 'hex'), expectedKey.length)
  );
  return actualKey.length === expectedKey.length && crypto.timingSafeEqual(actualKey, expectedKey);
}

function resetCodeHash(code) {
  return crypto.createHash('sha256').update(code).digest('hex');
}

// ==========================================
// ALERT VIDEO STORAGE
// ==========================================

const ALERT_VIDEO_DIR = path.join(
    __dirname,
    'uploads',
    'alerts'
);

fs.mkdirSync(ALERT_VIDEO_DIR, {
    recursive: true
});

const storage = multer.diskStorage({
    destination: (req, file, cb) => {
        cb(null, ALERT_VIDEO_DIR);
    },

    filename: (req, file, cb) => {
        const alertID = req.params.alertID;

        cb(
            null,
            `alert_${alertID}_${Date.now()}.mp4`
        );
    }
});

const upload = multer({
    storage: storage,

    limits: {
        fileSize: 30 * 1024 * 1024
    },

    fileFilter: (req, file, cb) => {
        if (
            file.mimetype === 'video/mp4'
        ) {
            cb(null, true);
        } else {
            cb(new Error('Only MP4 videos are allowed.'));
        }
    }
});

// Make uploaded videos accessible through HTTP.
app.use(
    '/uploads',
    express.static(path.join(__dirname, 'uploads'))
);

let cameraSession = {
  tripID: null,
  userID: null,
  state: 'STOPPED'
};

app.use(cors());
app.use(express.json());

// Test API connection
app.get('/health', (req, res) => {
  res.json({
    message: 'SafeDrive API is running!'
  });
});

app.get('/camera/session', (req, res) => {

  const isMonitoring = cameraSession.state === 'RUNNING';

  res.json({
    tripID: cameraSession.tripID,
    userID: cameraSession.userID,
    state: cameraSession.state,
    isMonitoring: isMonitoring,
    cameraShouldRun: isMonitoring
  });

});

// Get all registered drivers
app.get('/users', (req, res) => {
  db.query('SELECT userID, username, email FROM user',
    (err, results) => {
      if (err) {
        return res.status(500).json({ error: err.message });
      }

      res.json(results);
    }
  );
});

// Add a family-circle member by their unique username.
app.post('/family-circle/:parentUserID/members', (req, res) => {
    const parentUserID = Number(req.params.parentUserID);
    const inviteCode = req.body.inviteCode?.trim().toUpperCase();

    if (!Number.isInteger(parentUserID) || parentUserID <= 0 || !inviteCode) {
        return res.status(400).json({
            message: 'Enter a valid User ID and invite code.'
        });
    }

    // Find user using invite code
    const findUserSql = `
        SELECT userID, username
        FROM user
        WHERE inviteCode = ?
    `;

    db.query(findUserSql, [inviteCode], (err, results) => {
        if (err) {
            return res.status(500).json({
                message: 'Database error.',
                error: err.message
            });
        }

        if (results.length === 0) {
            return res.status(404).json({
                message: 'Invalid invite code. User not found.'
            });
        }

        const memberUserID = results[0].userID;

        // Prevent adding yourself
        if (parentUserID === Number(memberUserID)) {
            return res.status(400).json({
                message: 'You cannot add yourself.'
            });
        }

        // Check whether relationship already exists
        const checkSql = `
            SELECT circleID
            FROM family_circle
            WHERE parentUserID = ?
            AND memberUserID = ?
        `;

        db.query(checkSql, [parentUserID, memberUserID], (checkErr, existing) => {
            if (checkErr) {
                return res.status(500).json({
                    message: 'Failed to check family member.',
                    error: checkErr.message
                });
            }

            if (existing.length > 0) {
                return res.status(409).json({
                    message: 'This user is already in your family circle.'
                });
            }

            // Add family member
            const insertSql = `
                INSERT INTO family_circle
                (parentUserID, memberUserID, status)
                VALUES (?, ?, 'Active')
            `;

            db.query(
                insertSql,
                [parentUserID, memberUserID],
                (insertErr) => {
                    if (insertErr) {
                        return res.status(500).json({
                            message: 'Failed to add family member.',
                            error: insertErr.message
                        });
                    }

                    return res.status(201).json({
                        message: 'Family member added successfully!',
                        memberUserID: memberUserID,
                        username: results[0].username
                    });
                }
            );
        });
    });
});

// Return active circle members with their latest shared location.
app.get('/family-circle/:parentUserID/members', (req, res) => {
  const parentUserID = Number(req.params.parentUserID);
  if (!Number.isInteger(parentUserID) || parentUserID < 1) {
    return res.status(400).json({ message: 'A valid user ID is required.' });
  }
  const sql = `
    SELECT u.userID, u.username, fc.relationshipLabel, fc.status AS circleStatus,
      ll.latitude, ll.longitude, ll.locationName, ll.speedKmh,
      CASE
        WHEN EXISTS (
          SELECT 1 FROM alert_notification an
          WHERE an.tripID = ll.tripID AND an.alertStatus = 'Active'
        ) THEN 'Alert Active'
        ELSE COALESCE(ll.driverStatus, 'Offline')
      END AS driverStatus,
      ll.isSharing, ll.tripID, ll.recordedAt, ts.tripTitle, ts.startTime
    FROM family_circle fc
    JOIN \`user\` u ON u.userID = fc.memberUserID
    LEFT JOIN live_location ll ON ll.userID = u.userID
    LEFT JOIN trip_session ts ON ts.tripID = ll.tripID
    WHERE fc.parentUserID = ? AND fc.status = 'Active'
    ORDER BY fc.createdAt DESC`;
  db.query(sql, [parentUserID], (err, results) => {
    if (err) return res.status(500).json({ message: 'Could not load family locations.' });
    res.json(results);
  });
});

// Remove a member from this user's circle. Only the link is deleted, not the account.
app.delete('/family-circle/:parentUserID/members/:memberUserID', (req, res) => {
  const parentUserID = Number(req.params.parentUserID);
  const memberUserID = Number(req.params.memberUserID);
  if (!Number.isInteger(parentUserID) || parentUserID < 1 ||
      !Number.isInteger(memberUserID) || memberUserID < 1) {
    return res.status(400).json({ message: 'A valid user ID and member ID are required.' });
  }
  db.query(
    'DELETE FROM family_circle WHERE parentUserID = ? AND memberUserID = ?',
    [parentUserID, memberUserID],
    (err, result) => {
      if (err) return res.status(500).json({ message: 'Could not remove this family member.' });
      if (!result.affectedRows) return res.status(404).json({ message: 'This member is not in your circle.' });
      res.json({ message: 'Family member removed.' });
    },
  );
});

app.post('/live-location/:userID/sharing', (req, res) => {
  const userID = Number(req.params.userID);
  const isSharing = req.body.isSharing === true;
  if (!Number.isInteger(userID) || userID < 1) {
    return res.status(400).json({ message: 'A valid user ID is required.' });
  }
  db.query('UPDATE live_location SET isSharing = ? WHERE userID = ?', [isSharing ? 1 : 0, userID], (err, result) => {
    if (err) return res.status(500).json({ message: 'Could not update location sharing.' });
    if (!result.affectedRows) return res.status(404).json({ message: 'No live location is registered for this user yet.' });
    res.json({ message: isSharing ? 'Location sharing resumed.' : 'Location sharing paused.' });
  });
});

// Update the latest shared point and append it to location history.
app.post('/live-location', (req, res) => {
  const { userID, tripID = null, latitude, longitude, locationName = null,
    speedKmh = 0, driverStatus = 'Attentive', isSharing = true } = req.body;
  const allowedStatuses = ['Alert Active', 'Attentive', 'Rest Stop', 'Offline'];
  if (!Number.isInteger(Number(userID)) || Number(userID) < 1 ||
      !Number.isFinite(Number(latitude)) || !Number.isFinite(Number(longitude)) ||
      !allowedStatuses.includes(driverStatus)) {
    return res.status(400).json({ message: 'Valid user ID, coordinates, and driver status are required.' });
  }
  const values = [Number(userID), tripID || null, Number(latitude), Number(longitude),
    locationName, Number(speedKmh) || 0, driverStatus, isSharing ? 1 : 0];
  db.query(
    `INSERT INTO live_location
      (userID, tripID, latitude, longitude, locationName, speedKmh, driverStatus, isSharing, recordedAt)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, NOW())
     ON DUPLICATE KEY UPDATE tripID = VALUES(tripID), latitude = VALUES(latitude),
       longitude = VALUES(longitude), locationName = VALUES(locationName),
       speedKmh = VALUES(speedKmh), driverStatus = VALUES(driverStatus),
       isSharing = VALUES(isSharing), recordedAt = NOW()`,
    values,
    (err) => {
      if (err) return res.status(500).json({ message: 'Could not update live location.' });
      if (!isSharing) return res.json({ message: 'Location sharing paused.' });
      db.query(
        `SELECT historyID FROM location_history
         WHERE userID = ?
           AND recordedAt >= DATE_SUB(NOW(), INTERVAL ${LOCATION_HISTORY_SAMPLE_MINUTES} MINUTE)
         LIMIT 1`,
        [Number(userID)],
        (checkErr, recentPoints) => {
          if (checkErr) return res.status(500).json({ message: 'Could not check location history.' });
          if (recentPoints.length > 0) return res.json({ message: 'Location updated.' });
          db.query(
            `INSERT INTO location_history
              (userID, tripID, latitude, longitude, locationName, speedKmh, recordedAt)
             VALUES (?, ?, ?, ?, ?, ?, NOW())`,
            values.slice(0, 6),
            (historyErr) => {
              if (historyErr) return res.status(500).json({ message: 'Location updated, but history could not be saved.' });
              res.json({ message: 'Location updated.' });
            },
          );
        },
      );
    },
  );
});

function pruneLocationHistory() {
  db.query(
    `DELETE FROM location_history
     WHERE recordedAt < DATE_SUB(NOW(), INTERVAL ${LOCATION_HISTORY_RETENTION_DAYS} DAY)`,
    (err, result) => {
      if (err) {
        console.error('Location-history cleanup failed:', err.message);
        return;
      }
      if (result.affectedRows > 0) {
        console.log(
          `Removed ${result.affectedRows} location-history rows older than ${LOCATION_HISTORY_RETENTION_DAYS} days.`,
        );
      }
    },
  );
}

// Sign Up / register a new user
app.post('/register', (req, res) => {
    const {
        username,
        email,
        phone,
        password,
        vehicle_type,
        plate_number
    } = req.body;

    // Validate required fields
    if (
        !username ||
        !email ||
        !phone ||
        !password ||
        !vehicle_type ||
        !plate_number
    ) {
        return res.status(400).json({
            message: 'Please complete all registration fields.'
        });
    }

    if (password.length < 6) {
        return res.status(400).json({
            message: 'Password must be at least 6 characters.'
        });
    }

    const cleanEmail = email.trim().toLowerCase();

    // Check whether email already exists
    const checkEmailSql = `
        SELECT userID
        FROM user
        WHERE email = ?
    `;

    db.query(checkEmailSql, [cleanEmail], (err, results) => {

        if (err) {
            console.error('CHECK EMAIL ERROR:', err);

            return res.status(500).json({
                message: 'Database error.'
            });
        }

        if (results.length > 0) {
            return res.status(409).json({
                message: 'This email is already registered.'
            });
        }

        // Generate unique invite code
        generateUniqueInviteCode((codeErr, inviteCode) => {

            if (codeErr) {
                console.error('INVITE CODE ERROR:', codeErr);

                return res.status(500).json({
                    message: 'Failed to generate invite code.'
                });
            }

            // Insert user
            const userSql = `
                INSERT INTO user
                (username, email, phone, password, role, inviteCode)
                VALUES (?, ?, ?, ?, ?, ?)
            `;

            const userValues = [
                username.trim(),
                cleanEmail,
                phone.trim(),
                password,
                'user',
                inviteCode
            ];

            db.query(userSql, userValues, (userErr, userResult) => {

                if (userErr) {
                    console.error('REGISTER USER ERROR:', userErr);

                    return res.status(500).json({
                        message: 'Failed to register user.'
                    });
                }

                const newUserID = userResult.insertId;

                // Insert vehicle
                const vehicleSql = `
                    INSERT INTO vehicle
                    (userID, vehicle_type, plate_number, status)
                    VALUES (?, ?, ?, ?)
                `;

                const vehicleValues = [
                    newUserID,
                    vehicle_type,
                    plate_number.trim().toUpperCase(),
                    'Active'
                ];

                db.query(
                    vehicleSql,
                    vehicleValues,
                    (vehicleErr, vehicleResult) => {

                        if (vehicleErr) {
                            console.error('REGISTER VEHICLE ERROR:', vehicleErr);

                            return res.status(500).json({
                                message: 'User registered, but vehicle registration failed.'
                            });
                        }

                        res.status(201).json({
                            message: 'Registration successful!',
                            userID: newUserID,
                            vehicleID: vehicleResult.insertId,
                            username: username.trim(),
                            inviteCode: inviteCode
                        });

                    }
                );

            });

        });

    });
});


// LOGIN
app.post('/login', async (req, res) => {

    const { email, password } = req.body;

    if (!email || !password) {
        return res.status(400).json({
            message: 'Email and password are required.'
        });
    }

    const cleanEmail = email.trim().toLowerCase();

    const sql = `
        SELECT userID, username, email, phone, password, role, inviteCode
        FROM user
        WHERE email = ?
    `;

    db.query(sql, [cleanEmail], async (err, results) => {

        if (err) {
            console.error('LOGIN DATABASE ERROR:', err);

            return res.status(500).json({
                message: 'Database error.'
            });
        }

        if (results.length === 0) {
            return res.status(401).json({
                message: 'No account found with this email.'
            });
        }

        const user = results[0];

        const isValidPassword = await verifyPassword(
            user.password,
            password
        );

      if (!isValidPassword) {
          return res.status(401).json({
              message: 'Incorrect email or password.'
          });
      }

        // Return user information inside a user object
        return res.status(200).json({
            success: true,
            message: 'Login successful!',
            user: {
                userID: user.userID,
                username: user.username,
                email: user.email,
                phone: user.phone,
                role: user.role,
                inviteCode: user.inviteCode
            }
        });

    });

});

// Request a short-lived local demo code. The response does not reveal whether an account exists.
app.post('/password-reset/request', async (req, res) => {
  const email = typeof req.body.email === 'string' ? req.body.email.trim().toLowerCase() : '';
  if (!email) return res.status(400).json({ message: 'Enter your email address.' });
  const devResetMode = process.env.PASSWORD_RESET_DEV_MODE === 'true';
  if (!devResetMode) {
    return res.status(503).json({ message: 'Local demo password reset is not enabled.' });
  }

  const genericMessage = 'If an account exists, the reset code is printed in the backend terminal.';
  try {
    const [users] = await dbAsync.execute('SELECT userID FROM user WHERE email = ? LIMIT 1', [email]);
    if (users.length === 0) return res.json({ message: genericMessage });
    const userID = users[0].userID;

    const [recentCodes] = await dbAsync.execute(
      'SELECT resetID FROM password_reset_code WHERE userID = ? AND createdAt >= DATE_SUB(NOW(), INTERVAL 60 SECOND) LIMIT 1',
      [userID]
    );
    if (recentCodes.length > 0) return res.json({ message: genericMessage });

    const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
    const codeHash = resetCodeHash(code);
    await dbAsync.execute(
      'UPDATE password_reset_code SET usedAt = NOW() WHERE userID = ? AND usedAt IS NULL',
      [userID]
    );
    await dbAsync.execute(
      'INSERT INTO password_reset_code (userID, codeHash, expiresAt) VALUES (?, ?, DATE_ADD(NOW(), INTERVAL 10 MINUTE))',
      [userID, codeHash]
    );

    console.log(`[DEV ONLY] Password reset code for ${email}: ${code}`);
    res.json({ message: genericMessage });
  } catch (err) {
    console.error('PASSWORD RESET REQUEST ERROR:', err);
    res.status(500).json({ message: 'Could not request a password reset. Try again later.' });
  }
});

// Verify the one-time code and replace the account password.
app.post('/password-reset/confirm', async (req, res) => {
  const email = typeof req.body.email === 'string' ? req.body.email.trim().toLowerCase() : '';
  const code = typeof req.body.code === 'string' ? req.body.code.trim() : '';
  const password = typeof req.body.password === 'string' ? req.body.password : '';
  if (!email || !/^\d{6}$/.test(code) || password.length < 6) {
    return res.status(400).json({ message: 'Enter a valid code and a password of at least 6 characters.' });
  }

  try {
    const [users] = await dbAsync.execute('SELECT userID FROM user WHERE email = ? LIMIT 1', [email]);
    if (users.length === 0) {
      return res.status(400).json({ message: 'Invalid or expired reset code. Request a new one and try again.' });
    }

    const userID = users[0].userID;
    await dbAsync.beginTransaction();
    const [codes] = await dbAsync.execute(
      'SELECT resetID, codeHash, attemptCount FROM password_reset_code WHERE userID = ? AND usedAt IS NULL AND expiresAt > NOW() ORDER BY resetID DESC LIMIT 1 FOR UPDATE',
      [userID]
    );
    if (codes.length === 0 || Number(codes[0].attemptCount) >= 5) {
      await dbAsync.rollback();
      return res.status(400).json({ message: 'Invalid or expired reset code. Request a new one and try again.' });
    }

    const reset = codes[0];
    const providedHash = resetCodeHash(code);
    const matches = crypto.timingSafeEqual(Buffer.from(reset.codeHash), Buffer.from(providedHash));
    if (!matches) {
      const attempts = Number(reset.attemptCount) + 1;
      await dbAsync.execute(
        'UPDATE password_reset_code SET attemptCount = ?, usedAt = IF(? >= 5, NOW(), usedAt) WHERE resetID = ?',
        [attempts, attempts, reset.resetID]
      );
      await dbAsync.commit();
      return res.status(400).json({ message: 'Invalid or expired reset code. Request a new one and try again.' });
    }

    const passwordHash = await hashPassword(password);
    await dbAsync.execute('UPDATE user SET password = ? WHERE userID = ?', [passwordHash, userID]);
    await dbAsync.execute(
      'UPDATE password_reset_code SET usedAt = NOW() WHERE userID = ? AND usedAt IS NULL',
      [userID]
    );
    await dbAsync.commit();
    res.json({ message: 'Password updated. You can now log in with your new password.' });
  } catch (err) {
    try { await dbAsync.rollback(); } catch (_) {}
    console.error('PASSWORD RESET CONFIRM ERROR:', err);
    res.status(500).json({ message: 'Could not reset the password. Try again later.' });
  }
});
// trip history page 
// 1. Get all trips for a specific user
app.get('/trips/:userID', (req, res) => {
  const { userID } = req.params;

  const sql = `
    SELECT
      tripID,
      userID,
      vehicleID,
      COALESCE(tripTitle, CONCAT('Trip #', tripID)) AS tripTitle,
      startTime,
      endTime,
      durationSeconds,
      totalAlerts,
      tripStatus,
      videoURL,
      videoStartTime,
      camera_type,
      createdAt,
      updatedAt
    FROM trip_session
    WHERE userID = ?
    ORDER BY startTime DESC
  `;

  db.query(sql, [userID], (err, results) => {
    if (err) {
      return res.status(500).json({
        message: 'Failed to fetch trips.',
        error: err.message
      });
    }

    res.json(results);
  });
});

//2. Create a new trip record
app.post('/trips', (req, res) => {
  const { userID, cameraType } = req.body;
  const camera_type = cameraType;

  if (!Number.isInteger(Number(userID)) || Number(userID) < 1) {
    return res.status(400).json({
      message: 'A valid userID is required.'
    });
  }
  const validCameraTypes = ['RPI', 'PHONE'];

  if (!validCameraTypes.includes(camera_type)) {
    return res.status(400).json({
      message: 'Invalid camera type. Use RPI or PHONE.'
    });
  }

  if (
  cameraSession.state === 'RUNNING' ||
  cameraSession.state === 'PAUSED'
) {
  return res.status(409).json({
    message: 'Another monitoring session is already active.'
  });
}

  const getVehicleSql = `
    SELECT vehicleID
    FROM vehicle
    WHERE userID = ? AND status = 'Active'
    LIMIT 1
  `;

  db.query(getVehicleSql, [Number(userID)], (err, vehicleResults) => {
    if (err) {
      return res.status(500).json({
        message: 'Database error looking up vehicle.',
        error: err.message
      });
    }

    const vehicleID = vehicleResults.length > 0
      ? vehicleResults[0].vehicleID
      : null;

    const insertSql = `
  INSERT INTO trip_session
    (userID, vehicleID, startTime, endTime,
     durationSeconds, totalAlerts, tripStatus, camera_type)
  VALUES (?, ?, NOW(), NULL, 0, 0, 'Ongoing', ?)
`;

db.query(
  insertSql,
  [Number(userID), vehicleID, cameraType],
      (insertErr, result) => {
        if (insertErr) {
          return res.status(500).json({
            message: 'Failed to start monitoring session.',
            error: insertErr.message
          });
        }

        // Activate the camera monitoring session
        cameraSession = {
          tripID: result.insertId,
          userID: Number(userID),
          cameraType: camera_type,
          state: 'RUNNING'
        };

        res.status(201).json({
          message: 'Monitoring session started!',
          tripID: result.insertId,
          tripStatus: 'Ongoing',
          cameraType: camera_type,
          cameraState: cameraSession.state
        });
      }
    );
  });
});

function formatMySQLDateTime(dateString) {
  return new Date(dateString)
    .toISOString()
    .slice(0, 19)
    .replace('T', ' ');
}

//3. Update an existing trip record
// UPDATE: EDIT TRIP TITLE ONLY
app.put('/trips/:tripID/title', (req, res) => {
  const { tripID } = req.params;
  const { tripTitle } = req.body;

  // Validate title
  if (!tripTitle || !tripTitle.trim()) {
    return res.status(400).json({
      message: 'Trip title cannot be empty.'
    });
  }

  if (tripTitle.trim().length > 100) {
    return res.status(400).json({
      message: 'Trip title cannot exceed 100 characters.'
    });
  }

  const sql = `
    UPDATE trip_session
    SET
      tripTitle = ?,
      updatedAt = NOW()
    WHERE tripID = ?
  `;

  const values = [
    tripTitle.trim(),
    tripID
  ];

  console.log('UPDATE TRIP TITLE:', values);

  db.query(sql, values, (err, result) => {
    if (err) {
      console.error('UPDATE TRIP TITLE ERROR:', err);

      return res.status(500).json({
        message: 'Failed to update trip title.',
        error: err.message
      });
    }

    if (result.affectedRows === 0) {
      return res.status(404).json({
        message: 'Trip not found.'
      });
    }

    res.json({
      message: 'Trip title updated successfully!'
    });
  });
});

//4. Delete a trip record
app.delete('/trips/:tripID', (req, res) => {
  const { tripID } = req.params;

  const sql = `
    DELETE FROM trip_session
    WHERE tripID = ?
  `;

  db.query(sql, [tripID], (err, result) => {
    if (err) {
      return res.status(500).json({
        message: 'Failed to delete trip.',
        error: err.message
      });
    }

    if (result.affectedRows === 0) {
      return res.status(404).json({
        message: 'Trip not found.'
      });
    }

    res.json({
      message: 'Trip deleted successfully!'
    });
  });
});

//alert events for a specific trip
app.get('/trips/:tripID/alerts', (req, res) => {
    const { tripID } = req.params;

    const sql = `
        SELECT
            a.alertID,
            a.tripID,
            a.logID,
            a.alertType,
            a.drowsinessLevel,
            a.message,
            a.alertTime,
            a.alertStatus,
            a.videoURL,
            e.eyeState,
            e.confidence,
            e.closureDuration,
            e.timestamp AS detectionTimestamp
        FROM alert_notification AS a
        LEFT JOIN eye_state_log AS e
            ON a.logID = e.logID
        WHERE a.tripID = ?
        ORDER BY a.alertTime ASC
    `;

    db.query(sql, [tripID], (err, results) => {
        if (err) {
            console.error('GET TRIP ALERTS ERROR:', err);

            return res.status(500).json({
                message: 'Failed to fetch trip alerts.',
                error: err.message
            });
        }

        res.status(200).json(results);
    });
});


// 3. Save an eye-state detection
app.post('/trips/:tripID/eye-logs', (req, res) => {
  const tripID = Number(req.params.tripID);
  const { eyeState, confidence, closureDuration } = req.body;

  if (!Number.isInteger(tripID) || tripID < 1 ||
      !['Open', 'Closed'].includes(eyeState)) {
    return res.status(400).json({
      message: 'Valid tripID and eyeState (Open or Closed) are required.'
    });
  }

  const sql = `
    INSERT INTO eye_state_log
      (tripID, eyeState, confidence, closureDuration, timestamp)
    SELECT ?, ?, ?, ?, NOW()
    FROM trip_session
    WHERE tripID = ? AND tripStatus = 'Ongoing'
  `;

  db.query(
    sql,
    [
      tripID,
      eyeState,
      confidence ?? null,
      closureDuration ?? 0,
      tripID
    ],
    (err, result) => {
      if (err) {
        return res.status(500).json({
          message: 'Failed to save eye-state log.',
          error: err.message
        });
      }

      if (result.affectedRows === 0) {
        return res.status(404).json({
          message: 'Ongoing trip not found.'
        });
      }

      res.status(201).json({
        message: 'Eye-state log saved.',
        logID: result.insertId
      });
    }
  );
});


// 4. Save a drowsiness or microsleep alert
app.post('/trips/:tripID/alerts', (req, res) => {
  const tripID = Number(req.params.tripID);

  const {
    alertType,
    drowsinessLevel,
    message,
    logID
  } = req.body;

  const allowedTypes = ['Drowsiness', 'Microsleep'];
  const allowedLevels = ['Low', 'Moderate', 'High'];

  if (!Number.isInteger(tripID) || tripID < 1 ||
      !allowedTypes.includes(alertType) ||
      !allowedLevels.includes(drowsinessLevel) ||
      !message?.trim()) {
    return res.status(400).json({
      message: 'Valid alertType, drowsinessLevel and message are required.'
    });
  }

  const sql = `
    INSERT INTO alert_notification
      (tripID, alertType, drowsinessLevel, message, logID, alertTime, alertStatus)
    SELECT ?, ?, ?, ?, ?, NOW(), 'Sent'
    FROM trip_session
    WHERE tripID = ? AND tripStatus = 'Ongoing'
  `;

  db.query(
    sql,
    [
      tripID,
      alertType,
      drowsinessLevel,
      message.trim(),
      logID ?? null,
      tripID
    ],
    (err, result) => {
      if (err) {
        return res.status(500).json({
          message: 'Failed to save alert.',
          error: err.message
        });
      }

      if (result.affectedRows === 0) {
        return res.status(404).json({
          message: 'Ongoing trip not found.'
        });
      }

      res.status(201).json({
        message: 'Alert saved successfully!',
        alertID: result.insertId
      });
    }
  );
});

// Pause monitoring session
app.put('/camera/session/:tripID/pause', (req, res) => {
  const tripID = Number(req.params.tripID);

  if (tripID !== cameraSession.tripID) {
    return res.status(404).json({
      message: 'Active monitoring session not found.'
    });
  }

  if (cameraSession.state !== 'RUNNING') {
    return res.status(400).json({
      message: 'Monitoring session is not running.'
    });
  }

  cameraSession.state = 'PAUSED';

  res.json({
    message: 'Monitoring session paused successfully!',
    tripID: cameraSession.tripID,
    state: cameraSession.state,
    cameraShouldRun: true
  });
});

// Resume monitoring session
app.put('/camera/session/:tripID/resume', (req, res) => {
  const tripID = Number(req.params.tripID);

  if (tripID !== cameraSession.tripID) {
    return res.status(404).json({
      message: 'Active monitoring session not found.'
    });
  }

  if (cameraSession.state !== 'PAUSED') {
    return res.status(400).json({
      message: 'Monitoring session is not paused.'
    });
  }

  cameraSession.state = 'RUNNING';

  res.json({
    message: 'Monitoring session resumed successfully!',
    tripID: cameraSession.tripID,
    state: cameraSession.state,
    cameraShouldRun: true
  });
});

// 5. Finish a monitoring session
app.put('/trips/:tripID/finish', (req, res) => {
  const tripID = Number(req.params.tripID);

  if (!Number.isInteger(tripID) || tripID < 1) {
    return res.status(400).json({
      message: 'A valid tripID is required.'
    });
  }

  const sql = `
    UPDATE trip_session
    SET
      endTime = NOW(),
      durationSeconds = TIMESTAMPDIFF(SECOND, startTime, NOW()),
      totalAlerts = (
        SELECT COUNT(*)
        FROM alert_notification
        WHERE tripID = ?
      ),
      tripStatus = 'Completed',
      updatedAt = NOW()
    WHERE tripID = ? AND tripStatus = 'Ongoing'
  `;

  db.query(sql, [tripID, tripID], (err, result) => {
    if (err) {
      return res.status(500).json({
        message: 'Failed to finish monitoring session.',
        error: err.message
      });
    }

    if (result.affectedRows === 0) {
      return res.status(404).json({
        message: 'Ongoing trip not found or already completed.'
      });
    }

    if (cameraSession.tripID === tripID) {
      cameraSession.state = 'STOPPED';
      cameraSession.tripID = null;
      cameraSession.userID = null;
    }

    res.json({
      message: 'Monitoring session completed successfully!',
      tripID: tripID,
      cameraState: 'STOPPED'
    });
  });
});

// Get video for a specific microsleep alert
app.get('/alerts/:alertID/video', (req, res) => {
    const alertID = Number(req.params.alertID);

    if (!Number.isInteger(alertID) || alertID < 1) {
        return res.status(400).json({
            message: 'A valid alertID is required.'
        });
    }

    const sql = `
        SELECT
            alertID,
            tripID,
            alertTime,
            videoURL
        FROM alert_notification
        WHERE alertID = ?
          AND alertType = 'Microsleep'
        LIMIT 1
    `;

    db.query(sql, [alertID], (err, results) => {
        if (err) {
            return res.status(500).json({
                message: 'Failed to fetch alert video.',
                error: err.message
            });
        }

        if (results.length === 0) {
            return res.status(404).json({
                message: 'Microsleep alert not found.'
            });
        }

        res.json(results[0]);
    });
});

// Profile data and the driver's linked vehicles.
app.get('/users/:userID/profile', async (req, res) => {
  const userID = Number(req.params.userID);

  try {
    const [users] = await dbAsync.execute(
      `SELECT userID, username, email, phone, role, createdAt
       FROM user WHERE userID = ?`,
      [userID]
    );

    if (users.length === 0) {
      return res.status(404).json({ message: 'Profile not found.' });
    }

    const [vehicles] = await dbAsync.execute(
      `SELECT vehicleID, userID, vehicle_type, plate_number, status
       FROM vehicle WHERE userID = ?
       ORDER BY CASE WHEN LOWER(status) = 'active' THEN 0 ELSE 1 END, vehicleID`,
      [userID]
    );

    res.json({ user: users[0], vehicles });
  } catch (err) {
    console.error('GET PROFILE ERROR:', err);
    res.status(500).json({ message: 'Failed to load profile.' });
  }
});

// Update the driver's saved profile and the selected vehicle details.
app.put('/users/:userID/profile', async (req, res) => {
  const userID = Number(req.params.userID);
  const { username, email, phone, vehicleID, vehicleType, plateNumber } = req.body;

  if (!username?.trim() || !email?.trim()) {
    return res.status(400).json({ message: 'Name and email are required.' });
  }

  try {
    const [users] = await dbAsync.execute(
      'SELECT userID FROM user WHERE userID = ?',
      [userID]
    );
    if (users.length === 0) {
      return res.status(404).json({ message: 'Profile not found.' });
    }

    if (vehicleID != null) {
      const [vehicles] = await dbAsync.execute(
        'SELECT vehicleID FROM vehicle WHERE vehicleID = ? AND userID = ?',
        [vehicleID, userID]
      );
      if (vehicles.length === 0) {
        return res.status(404).json({ message: 'Vehicle not found.' });
      }
    }

    await dbAsync.beginTransaction();
    await dbAsync.execute(
      'UPDATE user SET username = ?, email = ?, phone = ? WHERE userID = ?',
      [username.trim(), email.trim().toLowerCase(), (phone || '').trim(), userID]
    );

    if (vehicleID != null) {
      await dbAsync.execute(
        `UPDATE vehicle SET vehicle_type = ?, plate_number = ?
         WHERE vehicleID = ? AND userID = ?`,
        [vehicleType || '', (plateNumber || '').trim().toUpperCase(), vehicleID, userID]
      );
    }

    await dbAsync.commit();
    res.json({ message: 'Profile updated successfully.' });
  } catch (err) {
    try { await dbAsync.rollback(); } catch (_) {}
    if (err.code === 'ER_DUP_ENTRY') {
      return res.status(409).json({ message: 'That email address is already in use.' });
    }
    console.error('UPDATE PROFILE ERROR:', err);
    res.status(500).json({ message: 'Failed to update profile.' });
  }
});


// CHANGE PASSWORD
app.post('/change-password', async (req, res) => {
  const { userID, currentPassword, newPassword } = req.body;

  // Validate input
  if (!userID || !currentPassword || !newPassword) {
    return res.status(400).json({
      success: false,
      message: 'Please complete all password fields.'
    });
  }

  if (newPassword.length < 8) {
    return res.status(400).json({
      success: false,
      message: 'New password must be at least 8 characters.'
    });
  }

  if (currentPassword === newPassword) {
    return res.status(400).json({
      success: false,
      message: 'New password must be different from your current password.'
    });
  }

  try {
    // Get the user's current password
    const [users] = await dbAsync.execute(
      'SELECT password FROM user WHERE userID = ?',
      [Number(userID)]
    );

    if (users.length === 0) {
      return res.status(404).json({
        success: false,
        message: 'User account not found.'
      });
    }

    // Verify current password
    const isValid = await verifyPassword(
      users[0].password,
      currentPassword
    );

    if (!isValid) {
      return res.status(401).json({
        success: false,
        message: 'Current password is incorrect.'
      });
    }

    // Hash and save new password
    const newPasswordHash = await hashPassword(newPassword);

    await dbAsync.execute(
      'UPDATE user SET password = ? WHERE userID = ?',
      [newPasswordHash, Number(userID)]
    );

    return res.status(200).json({
      success: true,
      message: 'Password changed successfully!'
    });

  } catch (err) {
    console.error('CHANGE PASSWORD ERROR:', err);

    return res.status(500).json({
      success: false,
      message: 'Failed to change password. Please try again.'
    });
  }
});

// Emergency contacts belong to one driver and are stored separately from user preferences.
app.get('/users/:userID/emergency-contacts', async (req, res) => {
  const userID = Number(req.params.userID);
  try {
    const [contacts] = await dbAsync.execute(
      `SELECT contactID, userID, name, relationship, phone
       FROM emergency_contact WHERE userID = ? ORDER BY contactID`,
      [userID]
    );
    res.json({ contacts });
  } catch (err) {
    console.error('GET EMERGENCY CONTACTS ERROR:', err);
    if (err.code === 'ER_NO_SUCH_TABLE') {
      return res.status(503).json({
        message: 'Run database/emergency_contact_migration.sql to set up emergency contacts.'
      });
    }
    res.status(500).json({ message: 'Failed to load emergency contacts.' });
  }
});

app.post('/users/:userID/emergency-contacts', async (req, res) => {
  const userID = Number(req.params.userID);
  const name = typeof req.body.name === 'string' ? req.body.name.trim() : '';
  const phone = typeof req.body.phone === 'string' ? req.body.phone.trim() : '';
  const relationship = typeof req.body.relationship === 'string'
    ? req.body.relationship.trim()
    : '';
  if (!name || !phone) {
    return res.status(400).json({ message: 'Name and phone number are required.' });
  }

  try {
    const [result] = await dbAsync.execute(
      `INSERT INTO emergency_contact (userID, name, relationship, phone)
       VALUES (?, ?, ?, ?)`,
      [userID, name, relationship || null, phone]
    );
    const [contacts] = await dbAsync.execute(
      `SELECT contactID, userID, name, relationship, phone
       FROM emergency_contact WHERE contactID = ?`,
      [result.insertId]
    );
    res.status(201).json({ message: 'Emergency contact added.', contact: contacts[0] });
  } catch (err) {
    console.error('ADD EMERGENCY CONTACT ERROR:', err);
    if (err.code === 'ER_NO_SUCH_TABLE') {
      return res.status(503).json({
        message: 'Run database/emergency_contact_migration.sql to set up emergency contacts.'
      });
    }
    res.status(500).json({ message: 'Failed to add emergency contact.' });
  }
});

app.put('/users/:userID/emergency-contacts/:contactID', async (req, res) => {
  const userID = Number(req.params.userID);
  const contactID = Number(req.params.contactID);
  const name = typeof req.body.name === 'string' ? req.body.name.trim() : '';
  const phone = typeof req.body.phone === 'string' ? req.body.phone.trim() : '';
  const relationship = typeof req.body.relationship === 'string'
    ? req.body.relationship.trim()
    : '';
  if (!name || !phone) {
    return res.status(400).json({ message: 'Name and phone number are required.' });
  }

  try {
    const [result] = await dbAsync.execute(
      `UPDATE emergency_contact SET name = ?, relationship = ?, phone = ?
       WHERE contactID = ? AND userID = ?`,
      [name, relationship || null, phone, contactID, userID]
    );
    if (result.affectedRows === 0) {
      return res.status(404).json({ message: 'Emergency contact not found.' });
    }
    res.json({ message: 'Emergency contact updated.' });
  } catch (err) {
    console.error('UPDATE EMERGENCY CONTACT ERROR:', err);
    if (err.code === 'ER_NO_SUCH_TABLE') {
      return res.status(503).json({
        message: 'Run database/emergency_contact_migration.sql to set up emergency contacts.'
      });
    }
    res.status(500).json({ message: 'Failed to update emergency contact.' });
  }
});

app.delete('/users/:userID/emergency-contacts/:contactID', async (req, res) => {
  const userID = Number(req.params.userID);
  const contactID = Number(req.params.contactID);
  try {
    const [result] = await dbAsync.execute(
      'DELETE FROM emergency_contact WHERE contactID = ? AND userID = ?',
      [contactID, userID]
    );
    if (result.affectedRows === 0) {
      return res.status(404).json({ message: 'Emergency contact not found.' });
    }
    res.json({ message: 'Emergency contact deleted.' });
  } catch (err) {
    console.error('DELETE EMERGENCY CONTACT ERROR:', err);
    if (err.code === 'ER_NO_SUCH_TABLE') {
      return res.status(503).json({
        message: 'Run database/emergency_contact_migration.sql to set up emergency contacts.'
      });
    }
    res.status(500).json({ message: 'Failed to delete emergency contact.' });
  }
});

// Mark one of the driver's own vehicles as active.
app.put('/users/:userID/vehicles/:vehicleID/active', async (req, res) => {
  const userID = Number(req.params.userID);
  const vehicleID = Number(req.params.vehicleID);

  try {
    const [vehicles] = await dbAsync.execute(
      'SELECT vehicleID FROM vehicle WHERE vehicleID = ? AND userID = ?',
      [vehicleID, userID]
    );
    if (vehicles.length === 0) {
      return res.status(404).json({ message: 'Vehicle not found.' });
    }

    await dbAsync.beginTransaction();
    await dbAsync.execute(
      "UPDATE vehicle SET status = 'Inactive' WHERE userID = ?",
      [userID]
    );
    await dbAsync.execute(
      "UPDATE vehicle SET status = 'Active' WHERE vehicleID = ? AND userID = ?",
      [vehicleID, userID]
    );
    await dbAsync.commit();
    res.json({ message: 'Active vehicle updated.' });
  } catch (err) {
    try { await dbAsync.rollback(); } catch (_) {}
    console.error('ACTIVATE VEHICLE ERROR:', err);
    res.status(500).json({ message: 'Failed to update active vehicle.' });
  }
});

// Report data for either the most recent seven days or all saved records.
app.get('/reports/:userID', async (req, res) => {
  const userID = Number(req.params.userID);
  const allRecords = req.query.range === 'all';
  const reportPeriod = (column) => allRecords
    ? ''
    : `AND ${column} >= DATE_SUB(CURDATE(), INTERVAL 6 DAY)
       AND ${column} < DATE_ADD(CURDATE(), INTERVAL 1 DAY)`;

  try {
    const [tripRows] = await dbAsync.execute(
      `SELECT COUNT(*) AS totalTrips,
              COALESCE(AVG(CASE WHEN durationSeconds > 0 THEN durationSeconds END), 0) AS averageTripSeconds
       FROM trip_session
       WHERE userID = ? AND tripStatus = 'Completed'
         ${reportPeriod('startTime')}`,
      [userID]
    );

    const [alertRows] = await dbAsync.execute(
      `SELECT COUNT(*) AS totalAlerts
       FROM alert_notification a
       JOIN trip_session t ON t.tripID = a.tripID
       WHERE t.userID = ? ${reportPeriod('a.alertTime')}`,
      [userID]
    );

    const alertPeriodFormat = allRecords ? '%Y-%m' : '%Y-%m-%d';
    const [alertBuckets] = await dbAsync.execute(
      `SELECT DATE_FORMAT(a.alertTime, '${alertPeriodFormat}') AS period,
              COUNT(*) AS count
       FROM alert_notification a
       JOIN trip_session t ON t.tripID = a.tripID
       WHERE t.userID = ? ${reportPeriod('a.alertTime')}
       GROUP BY DATE_FORMAT(a.alertTime, '${alertPeriodFormat}')
       ORDER BY period`,
      [userID]
    );

    const [eyeStates] = await dbAsync.execute(
      `SELECT e.eyeState, COUNT(*) AS count
       FROM eye_state_log e
       JOIN trip_session t ON t.tripID = e.tripID
       WHERE t.userID = ? ${reportPeriod('e.timestamp')}
       GROUP BY e.eyeState`,
      [userID]
    );

    res.json({
      totalTrips: Number(tripRows[0].totalTrips),
      totalAlerts: Number(alertRows[0].totalAlerts),
      averageTripSeconds: Number(tripRows[0].averageTripSeconds),
      alertBucketType: allRecords ? 'month' : 'day',
      alertBuckets: alertBuckets.map((row) => ({
        period: row.period,
        count: Number(row.count)
      })),
      eyeStates: eyeStates.map((row) => ({
        state: row.eyeState,
        count: Number(row.count)
      }))
    });
  } catch (err) {
    console.error('GET REPORT ERROR:', err);
    res.status(500).json({ message: 'Failed to load report.' });
  }
});

// Delete the account only after the driver confirms their password.
app.delete('/users/:userID', async (req, res) => {
  const userID = Number(req.params.userID);
  const { password } = req.body;

  if (!password) {
    return res.status(400).json({ message: 'Password confirmation is required.' });
  }

  try {
    const [users] = await dbAsync.execute(
      'SELECT password FROM user WHERE userID = ?',
      [userID]
    );
    if (users.length === 0) {
      return res.status(404).json({ message: 'Account not found.' });
    }
    if (!(await verifyPassword(users[0].password, password))) {
      return res.status(401).json({ message: 'The password is incorrect.' });
    }

    await dbAsync.beginTransaction();
    await dbAsync.execute('DELETE FROM vehicle WHERE userID = ?', [userID]);
    await dbAsync.execute('DELETE FROM user WHERE userID = ?', [userID]);
    await dbAsync.commit();
    res.json({ message: 'Account and linked data deleted.' });
  } catch (err) {
    try { await dbAsync.rollback(); } catch (_) {}
    console.error('DELETE ACCOUNT ERROR:', err);
    res.status(500).json({ message: 'Failed to delete account.' });
  }
});

// ==========================================
// UPLOAD VIDEO FOR A SPECIFIC ALERT
// ==========================================

app.post(
    '/alerts/:alertID/video',
    upload.single('video'),
    (req, res) => {

        const alertID = Number(req.params.alertID);

        if (!req.file) {
            return res.status(400).json({
                message: 'Video file is required.'
            });
        }

        const videoURL =
            `/uploads/alerts/${req.file.filename}`;

        const sql = `
            UPDATE alert_notification
            SET videoURL = ?
            WHERE alertID = ?
            AND alertType = 'Microsleep'
        `;

        db.query(
            sql,
            [videoURL, alertID],
            (err, result) => {

                if (err) {
                    fs.unlink(req.file.path, () => {});

                    return res.status(500).json({
                        message: 'Failed to save video URL.',
                        error: err.message
                    });
                }

                if (result.affectedRows === 0) {
                    fs.unlink(req.file.path, () => {});

                    return res.status(404).json({
                        message: 'Microsleep alert not found.'
                    });
                }

                res.status(200).json({
                    message: 'Alert video uploaded successfully!',
                    alertID: alertID,
                    videoURL: videoURL
                });
            }
        );
    }
);

const port = Number(process.env.PORT) || 3000;
app.listen(port, '0.0.0.0', () => {
  console.log(`Server running on port ${port}`);
  pruneLocationHistory();
  const locationHistoryCleanupTimer = setInterval(
    pruneLocationHistory,
    24 * 60 * 60 * 1000,
  );
  locationHistoryCleanupTimer.unref();
});

//invite family members to share their live location with the parent user
function generateUniqueInviteCode(callback) {
    const inviteCode = crypto.randomBytes(4)
        .toString('hex')
        .toUpperCase();

    const sql = `
        SELECT userID
        FROM user
        WHERE inviteCode = ?
    `;

    db.query(sql, [inviteCode], (err, results) => {
        if (err) {
            return callback(err);
        }

        if (results.length > 0) {
            return generateUniqueInviteCode(callback);
        }

        callback(null, inviteCode);
    });
}
