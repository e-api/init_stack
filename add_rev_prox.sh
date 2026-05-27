#!/bin/bash

# --- Enhanced Reverse Proxy Configuration Script ---
# For Nginx installed from Debian repository
# Usage: ./add_reverse_proxy.sh <external_domain> <local_url>
# Example: ./add_reverse_proxy.sh mydomain.com http://127.0.0.1:3000

set -e

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

print_status() {
    echo -e "${GREEN}[+]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[!]${NC} $1"
}

print_error() {
    echo -e "${RED}[-]${NC} $1"
}

# Check arguments
if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <external_domain> <local_url>"
    echo "Example: $0 mydomain.com http://127.0.0.1:3000"
    exit 1
fi

EXTERNAL_DOMAIN=$1
LOCAL_URL=$2

# Check if Nginx is installed
if ! command -v nginx &> /dev/null; then
    print_error "Nginx is not installed. Please install it first:"
    print_error "sudo apt install -y nginx nginx-extras"
    exit 1
fi

# Check HTTP/3 support
NGINX_HAS_HTTP3=false
if nginx -V 2>&1 | grep -q "http_v3_module"; then
    NGINX_HAS_HTTP3=true
    print_status "Detected Nginx with HTTP/3 support"
else
    print_warning "Your Nginx version doesn't have HTTP/3 support"
    print_warning "HTTP/3 and QUIC directives will be omitted from configuration"
fi

# Debian-standard directories
NGINX_CONF_DIR="/etc/nginx"
SITES_AVAILABLE="$NGINX_CONF_DIR/sites-available"
SITES_ENABLED="$NGINX_CONF_DIR/sites-enabled"
SNIPPETS_DIR="$NGINX_CONF_DIR/snippets"
CERT_DIR="/etc/ssl/$EXTERNAL_DOMAIN"
LETSENCRYPT_DIR="/etc/letsencrypt/live/$EXTERNAL_DOMAIN"
LOG_DIR="/var/log/nginx"

# Check for Let's Encrypt certificates
if [ -d "$LETSENCRYPT_DIR" ] && [ -f "$LETSENCRYPT_DIR/fullchain.pem" ]; then
    print_status "Found Let's Encrypt certificates"
    CERT_DIR="$LETSENCRYPT_DIR"
fi

# File paths
SITE_CONF_FILE="$SITES_AVAILABLE/$EXTERNAL_DOMAIN.conf"
SITE_ENABLED_LINK="$SITES_ENABLED/$EXTERNAL_DOMAIN.conf"
ACCESS_LOG="$LOG_DIR/$EXTERNAL_DOMAIN-access.log"
ERROR_LOG="$LOG_DIR/$EXTERNAL_DOMAIN-error.log"

print_status "Creating reverse proxy for $EXTERNAL_DOMAIN -> $LOCAL_URL"

# Create directories
sudo mkdir -p "$SITES_AVAILABLE" "$SITES_ENABLED" "$SNIPPETS_DIR" "$CERT_DIR" "$LOG_DIR"

# Handle SSL certificates
if [ ! -f "$CERT_DIR/fullchain.pem" ] || [ ! -f "$CERT_DIR/privkey.pem" ]; then
    print_warning "No SSL certificates found. Choose an option:"
    print_warning "1. Let's Encrypt (recommended):"
    print_warning "   sudo apt install certbot python3-certbot-nginx"
    print_warning "   sudo certbot --nginx -d $EXTERNAL_DOMAIN"
    print_warning ""
    
    read -p "Create temporary self-signed certificates? (y/n): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        print_status "Creating temporary self-signed certificates..."
        sudo mkdir -p "$CERT_DIR"
        sudo openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
            -keyout "$CERT_DIR/privkey.pem" \
            -out "$CERT_DIR/fullchain.pem" \
            -subj "/CN=$EXTERNAL_DOMAIN" 2>/dev/null
        sudo chmod 600 "$CERT_DIR/privkey.pem"
        sudo chmod 644 "$CERT_DIR/fullchain.pem"
    else
        print_error "Cannot proceed without SSL certificates"
        exit 1
    fi
fi

# Create SSL configuration snippet
print_status "Creating SSL configuration snippet..."
sudo tee "$SNIPPETS_DIR/ssl-params.conf" > /dev/null <<'EOF'
ssl_protocols TLSv1.2 TLSv1.3;
ssl_ciphers EECDH+CHACHA20:EECDH+AES128:RSA+AES128:EECDH+AES256:RSA+AES256:EECDH+3DES:RSA+3DES:!MD5;
ssl_prefer_server_ciphers on;
ssl_session_tickets on;
ssl_session_cache shared:SSL:10m;
ssl_session_timeout 10m;
ssl_stapling on;
ssl_stapling_verify on;
resolver 8.8.8.8 8.8.4.4 valid=300s;
resolver_timeout 5s;
EOF

# Create security headers snippet
print_status "Creating security headers snippet..."
sudo tee "$SNIPPETS_DIR/security-headers.conf" > /dev/null <<'EOF'
add_header Strict-Transport-Security "max-age=31536000; includeSubDomains; preload" always;
add_header X-Content-Type-Options "nosniff" always;
add_header X-Frame-Options "SAMEORIGIN" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
add_header X-Permitted-Cross-Domain-Policies "none" always;
add_header Cross-Origin-Opener-Policy "same-origin" always;
add_header Cross-Origin-Resource-Policy "same-origin" always;
EOF

# Generate server configuration
print_status "Generating Nginx configuration..."

if [ "$NGINX_HAS_HTTP3" = true ]; then
    # Configuration with HTTP/3 support
    sudo tee "$SITE_CONF_FILE" > /dev/null <<'NGINXCONF'
# HTTP redirect to HTTPS
server {
    listen 80;
    listen [::]:80;
    server_name SERVER_NAME_PLACEHOLDER;
    return 301 https://$server_name$request_uri;
}

# HTTPS with HTTP/2 and HTTP/3
server {
    listen 443 ssl;
    listen 443 quic reuseport;
    listen [::]:443 ssl;
    listen [::]:443 quic;
    http2 on;
    http3 on;
    
    server_name SERVER_NAME_PLACEHOLDER;
    
    ssl_certificate CERT_DIR_PLACEHOLDER/fullchain.pem;
    ssl_certificate_key CERT_DIR_PLACEHOLDER/privkey.pem;
    
    include /etc/nginx/snippets/ssl-params.conf;
    include /etc/nginx/snippets/security-headers.conf;
    
    error_page 497 https://$host$request_uri;
    
    location / {
        proxy_pass PROXY_PASS_PLACEHOLDER;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port $server_port;
        
        proxy_connect_timeout 60s;
        proxy_send_timeout 600s;
        proxy_read_timeout 600s;
        
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_buffering off;
    }
    
    location ^~ /.well-known {
        allow all;
        root /var/www/html;
    }
    
    access_log ACCESS_LOG_PLACEHOLDER;
    error_log ERROR_LOG_PLACEHOLDER;
}
NGINXCONF
else
    # Configuration without HTTP/3
    sudo tee "$SITE_CONF_FILE" > /dev/null <<'NGINXCONF'
# HTTP redirect to HTTPS
server {
    listen 80;
    listen [::]:80;
    server_name SERVER_NAME_PLACEHOLDER;
    return 301 https://$server_name$request_uri;
}

# HTTPS with HTTP/2
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    
    server_name SERVER_NAME_PLACEHOLDER;
    
    ssl_certificate CERT_DIR_PLACEHOLDER/fullchain.pem;
    ssl_certificate_key CERT_DIR_PLACEHOLDER/privkey.pem;
    
    include /etc/nginx/snippets/ssl-params.conf;
    include /etc/nginx/snippets/security-headers.conf;
    
    error_page 497 https://$host$request_uri;
    
    location / {
        proxy_pass PROXY_PASS_PLACEHOLDER;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port $server_port;
        
        proxy_connect_timeout 60s;
        proxy_send_timeout 600s;
        proxy_read_timeout 600s;
        
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_buffering off;
    }
    
    location ^~ /.well-known {
        allow all;
        root /var/www/html;
    }
    
    access_log ACCESS_LOG_PLACEHOLDER;
    error_log ERROR_LOG_PLACEHOLDER;
}
NGINXCONF
fi

# Replace placeholders
sudo sed -i "s|SERVER_NAME_PLACEHOLDER|$EXTERNAL_DOMAIN www.$EXTERNAL_DOMAIN|g" "$SITE_CONF_FILE"
sudo sed -i "s|CERT_DIR_PLACEHOLDER|$CERT_DIR|g" "$SITE_CONF_FILE"
sudo sed -i "s|PROXY_PASS_PLACEHOLDER|$LOCAL_URL|g" "$SITE_CONF_FILE"
sudo sed -i "s|ACCESS_LOG_PLACEHOLDER|$ACCESS_LOG|g" "$SITE_CONF_FILE"
sudo sed -i "s|ERROR_LOG_PLACEHOLDER|$ERROR_LOG|g" "$SITE_CONF_FILE"

# Setup logs
sudo touch "$ACCESS_LOG" "$ERROR_LOG"
sudo chown www-data:adm "$ACCESS_LOG" "$ERROR_LOG" 2>/dev/null || true
sudo chmod 640 "$ACCESS_LOG" "$ERROR_LOG"

# Enable site
if [ -L "$SITE_ENABLED_LINK" ]; then
    sudo rm "$SITE_ENABLED_LINK"
fi
sudo ln -s "$SITE_CONF_FILE" "$SITE_ENABLED_LINK"
print_status "Site enabled"

# Test and reload
print_status "Testing Nginx configuration..."
if sudo nginx -t 2>&1; then
    print_status "Configuration test passed!"
    sudo systemctl reload nginx
    print_status "Nginx reloaded successfully"
    
    echo ""
    print_status "========================================="
    print_status "Reverse Proxy is now active:"
    print_status "  Domain: https://$EXTERNAL_DOMAIN"
    print_status "  Proxies to: $LOCAL_URL"
    print_status "========================================="
    
else
    print_error "Configuration test FAILED"
    sudo rm -f "$SITE_ENABLED_LINK"
    exit 1
fi
