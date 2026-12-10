require('dotenv').config();

const mysql = require('mysql2');

const connection = mysql.createConnection({
    host: process.env.DB_HOST,
    user: process.env.DB_USER,
    password: process.env.DB_PASSWORD,
    database: process.env.DB_NAME,
    port: process.env.DB_PORT,
    dateStrings: true,
    timezone: '+08:00'
});

connection.connect((err) => {
  if (err) {
    console.error('MySQL connection failed:', err);
    return;
  }

  connection.query("SET time_zone = '+00:00'", (timezoneError) => {
        if (timezoneError) {
            console.error('Failed to set MySQL timezone:', timezoneError);
            return;
        }

  console.log('Connected to SafeDrive MySQL!');
  console.log('MySQL timezone: UTC');
});
});

module.exports = connection;
