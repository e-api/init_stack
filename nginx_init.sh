#!/bin/bash
# Switch to Nginx Official Repository for Debian

# Install prerequisites
sudo apt install -y curl gnupg2 ca-certificates lsb-release debian-archive-keyring

# Import official Nginx signing key
curl https://nginx.org/keys/nginx_signing.key | gpg --dearmor \
    | sudo tee /usr/share/keyrings/nginx-archive-keyring.gpg >/dev/null

# Verify the key
gpg --dry-run --quiet --no-keyring --import --import-options import-show /usr/share/keyrings/nginx-archive-keyring.gpg

# Add Nginx official repository for Debian
echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] \
http://nginx.org/packages/mainline/debian/ $(lsb_release -cs) nginx" \
    | sudo tee /etc/apt/sources.list.d/nginx.list

# Set repository priority (optional but recommended)
echo -e "Package: *\nPin: origin nginx.org\nPin: release o=nginx\nPin-Priority: 900" \
    | sudo tee /etc/apt/preferences.d/99nginx

# Update and upgrade
sudo apt update
sudo apt upgrade -y

# Check what will be installed
apt list --upgradable nginx

# Install the latest Nginx
sudo apt install -y nginx

# Verify
nginx -v

# Start and enable Nginx
sudo systemctl start nginx
sudo systemctl enable nginx

# Configure firewall
if command -v ufw &> /dev/null; then
    sudo ufw allow 80/tcp comment 'HTTP'
    sudo ufw allow 443/tcp comment 'HTTPS'
    sudo ufw allow 443/udp comment 'HTTP/3 QUIC'
    sudo ufw --force enable
    echo "Firewall configured (UFW)"
elif command -v firewall-cmd &> /dev/null; then
    sudo firewall-cmd --permanent --add-service=http
    sudo firewall-cmd --permanent --add-service=https
    sudo firewall-cmd --permanent --add-port=443/udp
    sudo firewall-cmd --reload
    echo "Firewall configured (firewalld)"
else
    echo "No firewall detected. Open ports manually: 80/tcp, 443/tcp, 443/udp"
fi

echo "Nginx installation complete!"
