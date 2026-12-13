#!/bin/bash

BASE_DIR="$HOME/.local/qemu-vga"
mkdir -p "$BASE_DIR"
cd "$BASE_DIR" || exit 1

echo "Working dir: $BASE_DIR"

# Github repo:
API_URL="https://api.github.com/repos/michaelliao/qemu/releases/latest"

echo "Getting latest release from GitHub: $API_URL"

# Get download URL by GitHub API:
ZIP_URL=$(curl -s "$API_URL" | grep "browser_download_url" | grep -o 'https://[^"]*\.zip' | head -n 1)

if [ -z "$ZIP_URL" ]; then
    echo "Error: Unable to fetch the download link."
    exit 1
fi

ZIP_NAME=$(basename "$ZIP_URL")
echo "Downloading from: $ZIP_URL"

# Download to base dir:
curl -fL -o "$ZIP_NAME" "$ZIP_URL"

if [ ! -f "$ZIP_NAME" ]; then
    echo "Error: Download failed!"
    exit 1
fi

# Unzip the downloaded file:
echo "Unzipping: $ZIP_NAME..."
unzip -q -o "$ZIP_NAME"

# Get the name of the extracted dir from the zip archive:
NEW_DIR_NAME=$(unzip -Z1 "$ZIP_NAME" | head -n 1 | cut -d/ -f1)

if [ -z "$NEW_DIR_NAME" ] || [ ! -d "$BASE_DIR/$NEW_DIR_NAME" ]; then
    echo "Error: Failed to find the extracted directory from $ZIP_NAME!"
    rm -f "$ZIP_NAME"
    exit 1
fi

# Update symbol links:
echo "Updating symbolic links to $NEW_DIR_NAME..."
mkdir -p "$HOME/.local/bin"
ln -sfn "$BASE_DIR/$NEW_DIR_NAME/qemu-system-riscv32" "$HOME/.local/bin/qemu-system-riscv32-vga"
ln -sfn "$BASE_DIR/$NEW_DIR_NAME/qemu-system-riscv64" "$HOME/.local/bin/qemu-system-riscv64-vga"

# Clean up the downloaded zip file:
rm "$ZIP_NAME"

echo "Update complete. Current symbolic links:"
ls -l "$HOME/.local/bin/qemu-system-riscv32-vga" "$HOME/.local/bin/qemu-system-riscv64-vga"
