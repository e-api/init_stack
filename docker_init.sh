#!/bin/bash

set -e

GREEN='\033[0;32m'
NC='\033[0m'

echo -e "${GREEN}=== Installing Latest Docker for Debian 13 ===${NC}"

# 1. Download the official Docker installation script
echo -e "${GREEN}[1/2] Downloading official Docker install script...${NC}"
curl -fsSL https://get.docker.com -o get-docker.sh

# 2. Run the installation script
echo -e "${GREEN}[2/2] Running the Docker installer...${NC}"
sudo sh get-docker.sh

# 3. Add current user to docker group
echo -e "${GREEN}Adding user '$USER' to the docker group...${NC}"
sudo usermod -aG docker $USER

# 4. Clean up
rm get-docker.sh

echo -e "${GREEN}=== Docker installation complete! ===${NC}"
echo -e "Please log out and back in to use Docker without 'sudo'."
