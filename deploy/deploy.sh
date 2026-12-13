#!/bin/bash
# ===========================================
# GitOps Nexus - Deployment Script
# ===========================================
# Run this to deploy/update the application
# Usage: ./deploy/deploy.sh
# ===========================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

cd "$PROJECT_DIR"

echo "=========================================="
echo "GitOps Nexus - Deploying"
echo "=========================================="

# Check if .env exists
if [ ! -f .env ]; then
    echo "❌ Error: .env file not found!"
    echo "Copy .env.production.example to .env and fill in values"
    exit 1
fi

# Load environment variables safely
set -a
# shellcheck disable=SC1091
source .env
set +a

if [ -z "${DOMAIN:-}" ]; then
    echo "❌ Error: DOMAIN is not set in .env (e.g., DOMAIN=kunjdevgcp.duckdns.org)"
    exit 1
fi

# Pull latest code (if git repo)
if [ -d .git ]; then
    echo "📥 Pulling latest code..."
    git checkout -- nginx/conf.d/api.conf 2>/dev/null || true
    git pull origin main
fi

# Build API
echo "🔨 Building API..."
cd api
npm ci
npm run build
cd ..

# Build Worker
echo "🔨 Building Worker..."
cd worker
npm ci
# Copy prisma schema from api
mkdir -p prisma
cp ../api/prisma/schema.prisma prisma/
npx prisma generate
npm run build
cd ..

# Build sandbox image used by interactive sessions
echo "🔨 Building Sandbox Image..."
docker build -f worker/Dockerfile.sandbox -t gitops-sandbox:latest worker

# Ensure certbot directories exist for Nginx volume mounts
mkdir -p certbot/www certbot/conf

# Render Nginx config for the configured DOMAIN
echo "🔧 Configuring Nginx for ${DOMAIN}..."
if [ -f "./certbot/conf/live/${DOMAIN}/fullchain.pem" ]; then
    sed "s/__DOMAIN__/${DOMAIN}/g" nginx/templates/api.conf.https.template > nginx/conf.d/api.conf
    echo "✅ Using HTTPS Nginx config (existing Let's Encrypt certificate found)"
else
    sed "s/__DOMAIN__/${DOMAIN}/g" nginx/templates/api.conf.http.template > nginx/conf.d/api.conf
    echo "ℹ️  Using HTTP bootstrap Nginx config (run ./deploy/setup-ssl.sh ${DOMAIN} <email> after deployment)"
fi

# Build and start containers
echo "🐳 Building Docker images..."
docker compose -f docker-compose.prod.yml build

echo "🚀 Starting services..."
docker compose -f docker-compose.prod.yml up -d

# Wait for postgres
echo "⏳ Waiting for database..."
sleep 10

# Run migrations
echo "📊 Running database migrations..."
docker compose -f docker-compose.prod.yml exec -T api npx prisma migrate deploy

echo ""
echo "=========================================="
echo "✅ Deployment complete!"
echo "=========================================="
echo ""
echo "Services running:"
docker compose -f docker-compose.prod.yml ps
echo ""
echo "View logs: docker compose -f docker-compose.prod.yml logs -f"
echo ""
