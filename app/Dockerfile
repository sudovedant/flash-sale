FROM node:24-alpine
WORKDIR /app
COPY package*.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY src ./src
COPY public ./public
USER node
# The worker runs the same image with: node src/worker.js
CMD ["node", "src/api.js"]
