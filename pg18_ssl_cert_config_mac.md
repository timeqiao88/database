# PostgreSQL 18 SSL Configuration on macOS (Homebrew)

## Overview
Configure self-signed SSL certificate for PostgreSQL 18 on macOS with Apple Silicon (Homebrew).

## Prerequisites
- PostgreSQL 18 installed via Homebrew
- OpenSSL available (comes with macOS or via `brew install openssl`)

## Steps

### 1. Generate Self-Signed Certificate

```bash
cd /opt/homebrew/var/postgresql@18/

# Generate private key and self-signed certificate (2048-bit RSA, 1 year validity)
openssl req -new -x509 -days 365 -nodes -text \
  -out server.crt \
  -keyout server.key \
  -subj "/CN=localhost"

# Set proper permissions
chmod 600 server.key
chmod 644 server.crt
```

**Files created:**
- `/opt/homebrew/var/postgresql@18/server.crt` — certificate (public)
- `/opt/homebrew/var/postgresql@18/server.key` — private key (restricted)

### 2. Enable SSL in postgresql.conf

Edit `/opt/homebrew/var/postgresql@18/postgresql.conf`:

```conf
ssl = on
ssl_cert_file = 'server.crt'
ssl_key_file = 'server.key'
```

Or use sed:

```bash
sed -i '' 's/^#ssl = off/ssl = on/' postgresql.conf
sed -i '' "s|^#ssl_cert_file = 'server.crt'|ssl_cert_file = 'server.crt'|" postgresql.conf
sed -i '' "s|^#ssl_key_file = 'server.key'|ssl_key_file = 'server.key'|" postgresql.conf
```

### 3. Restart PostgreSQL

```bash
brew services restart postgresql@18
```

### 4. Verify SSL is Enabled

```bash
psql -p 5434 -d cookbook_db -c "SHOW ssl;"
# Expected output: on
```

### 5. Test Connection with SSL

```bash
# Basic SSL connection (encryption only, no cert verification)
psql "host=localhost port=5434 dbname=cookbook_db user=jordan sslmode=require" -c "SELECT version();"

# Full verification (encrypt + verify cert + hostname match)
psql "host=localhost port=5434 dbname=cookbook_db user=jordan sslmode=verify-full sslrootcert=/opt/homebrew/var/postgresql@18/client_trust.crt" -c "SELECT version();"
```

### 6. Export Certificate for Client Trust (Optional)

```bash
openssl x509 -in /opt/homebrew/var/postgresql@18/server.crt -out /opt/homebrew/var/postgresql@18/client_trust.crt
```

Distribute `client_trust.crt` to clients that need to verify the server.

## SSL Mode Reference

| Mode | Description |
|------|-------------|
| `disable` | No SSL (plaintext) |
| `require` | SSL encryption, no cert verification |
| `verify-ca` | Verify CA signature on certificate |
| `verify-full` | Verify CA + hostname match (most secure) |

## Client Configuration Options

### Option 1: Connection String
```bash
psql "host=localhost port=5434 dbname=cookbook_db user=jordan sslmode=verify-full sslrootcert=/path/to/client_trust.crt"
```

### Option 2: Environment Variables
```bash
export PGSSLCERT=/path/to/client_trust.crt
export PGSSLROOTCERT=/path/to/client_trust.crt
psql "host=localhost port=5434 dbname=cookbook_db user=jordan sslmode=verify-full"
```

### Option 3: PostgreSQL Service File (~/.pgpass or pg_service.conf)
```ini
[cookbook_ssl]
host=localhost
port=5434
dbname=cookbook_db
user=jordan
sslmode=verify-full
sslrootcert=/path/to/client_trust.crt
```

Then connect with: `psql service=cookbook_ssl`

## Security Notes

- **Self-signed certificates** are suitable for development/testing only
- **Production environments** should use CA-signed certificates (Let's Encrypt, DigiCert, etc.)
- **Private key permissions** must be 600 (owner read/write only)
- **Certificate rotation**: regenerate before expiry (check with `openssl x509 -in server.crt -enddate`)

## Troubleshooting

### Check certificate details
```bash
openssl x509 -in /opt/homebrew/var/postgresql@18/server.crt -text -noout
```

### Check expiration date
```bash
openssl x509 -in /opt/homebrew/var/postgresql@18/server.crt -enddate
```

### Verify key matches certificate
```bash
openssl x509 -noout -modulus -in server.crt | openssl md5
openssl rsa -noout -modulus -in server.key | openssl md5
# Both should output the same hash
```

### Check PostgreSQL logs for SSL errors
```bash
tail -f /opt/homebrew/var/postgresql@18/log/postgresql-*.log
```

## File Locations

- **Data directory**: `/opt/homebrew/var/postgresql@18/`
- **Configuration**: `/opt/homebrew/var/postgresql@18/postgresql.conf`
- **Certificate**: `/opt/homebrew/var/postgresql@18/server.crt`
- **Private key**: `/opt/homebrew/var/postgresql@18/server.key`
- **Client trust cert**: `/opt/homebrew/var/postgresql@18/client_trust.crt`
- **Logs**: `/opt/homebrew/var/postgresql@18/log/`

## References

- PostgreSQL SSL Support: https://www.postgresql.org/docs/current/ssl-tcp.html
- OpenSSL Documentation: https://www.openssl.org/docs/
- Homebrew PostgreSQL: https://docs.brew.sh/Formula/postgresql@18%
