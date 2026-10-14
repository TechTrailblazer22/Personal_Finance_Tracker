# Multi-stage Dockerfile for Nexus Finance React Frontend
# Stage 1: Build static assets with Node.js
FROM node:20-alpine AS build

WORKDIR /app

# Install dependencies first for Docker cache optimization
COPY package*.json ./
RUN npm ci

# Copy source and build production bundle
COPY . .
RUN npm run build

# Stage 2: High-performance Nginx web server
FROM nginx:alpine

# Copy built assets to Nginx html root
COPY --from=build /app/dist /usr/share/nginx/html

# Copy custom Nginx configuration with API proxy and SPA routing
COPY nginx.conf /etc/nginx/conf.d/default.conf

EXPOSE 80

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD wget -q --spider http://127.0.0.1/ || exit 1

CMD ["nginx", "-g", "daemon off;"]
