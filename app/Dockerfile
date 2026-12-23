FROM node:24-alpine
RUN apk upgrade --no-cache # Security fixes newer than the base image.
WORKDIR /app
COPY package*.json ./
# npm is only needed here. Removing it afterwards leaves less to attack.
RUN npm ci --omit=dev --no-audit --no-fund && rm -rf /usr/local/lib/node_modules /usr/local/bin/npm /usr/local/bin/npx /opt/yarn*
COPY src ./src
COPY public ./public
USER node
# The worker runs the same image with: node src/worker.js
CMD ["node", "src/api.js"]
