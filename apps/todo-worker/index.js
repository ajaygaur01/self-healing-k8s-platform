'use strict';

const express = require('express');
const { Kafka } = require('kafkajs');
const { Pool } = require('pg');
const promClient = require('prom-client');

const register = new promClient.Registry();
promClient.collectDefaultMetrics({ register });

const httpRequestsTotal = new promClient.Counter({
  name: 'http_requests_total',
  help: 'Total number of HTTP requests',
  labelNames: ['method', 'route', 'status_code'],
  registers: [register],
});

const httpRequestDuration = new promClient.Histogram({
  name: 'http_request_duration_seconds',
  help: 'HTTP request duration in seconds',
  labelNames: ['method', 'route', 'status_code'],
  registers: [register],
});

const createTableSql = 'CREATE TABLE IF NOT EXISTS todos (id UUID PRIMARY KEY, title TEXT NOT NULL, created_at TIMESTAMPTZ NOT NULL);';
const insertTodoSql = 'INSERT INTO todos (id, title, created_at) VALUES ($1, $2, $3) ON CONFLICT (id) DO NOTHING';

function parseConfig(env = process.env) {
  const brokers = (env.KAFKA_BROKERS || '').split(',').map((broker) => broker.trim()).filter(Boolean);
  const databaseUrl = env.DATABASE_URL;
  const port = Number(env.PORT || 8081);
  const processingDelayMs = Number(env.PROCESSING_DELAY_MS || 0);

  if (brokers.length === 0) throw new Error('KAFKA_BROKERS is required');
  if (!databaseUrl) throw new Error('DATABASE_URL is required');
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('PORT must be an integer from 1 to 65535');
  if (!Number.isFinite(processingDelayMs) || processingDelayMs < 0) {
    throw new Error('PROCESSING_DELAY_MS must be a non-negative number');
  }

  return {
    port,
    brokers,
    kafkaTopic: env.KAFKA_TOPIC || 'todos',
    databaseUrl,
    processingDelayMs,
  };
}

function createInsertValues(todo) {
  if (!todo || typeof todo.id !== 'string' || typeof todo.title !== 'string' || typeof todo.createdAt !== 'string') {
    throw new Error('Invalid todo event');
  }
  if (Number.isNaN(Date.parse(todo.createdAt))) throw new Error('Invalid todo event timestamp');

  return [todo.id, todo.title, new Date(todo.createdAt)];
}

function createApp() {
  const app = express();
  app.disable('x-powered-by');
  app.use((req, res, next) => {
    const stopTimer = httpRequestDuration.startTimer({ method: req.method, route: 'unmatched' });
    res.on('finish', () => {
      const labels = {
        method: req.method,
        route: req.route ? req.baseUrl + req.route.path : 'unmatched',
        status_code: String(res.statusCode),
      };
      httpRequestsTotal.inc(labels);
      stopTimer(labels);
    });
    next();
  });

  app.get('/healthz', (req, res) => res.status(200).json({ status: 'ok' }));
  app.get('/metrics', async (req, res, next) => {
    try {
      res.set('Content-Type', register.contentType);
      res.end(await register.metrics());
    } catch (error) {
      next(error);
    }
  });

  app.use((error, req, res, next) => {
    if (res.headersSent) return next(error);
    console.error('HTTP request failed:', error);
    return res.status(500).json({ error: 'internal server error' });
  });

  return app;
}

async function handleMessage({ message, pool, processingDelayMs }) {
  if (processingDelayMs > 0) {
    await new Promise((resolve) => setTimeout(resolve, processingDelayMs));
  }

  const todo = JSON.parse(message.value.toString());
  await pool.query(insertTodoSql, createInsertValues(todo));
}

async function start() {
  const config = parseConfig();
  const pool = new Pool({ connectionString: config.databaseUrl });
  const kafka = new Kafka({ clientId: 'todo-worker', brokers: config.brokers });
  const consumer = kafka.consumer({ groupId: 'todo-worker-group' });

  try {
    await pool.query(createTableSql);
    await consumer.connect();
    await consumer.subscribe({ topic: config.kafkaTopic });
    await consumer.run({
      eachMessage: ({ message }) => handleMessage({ message, pool, processingDelayMs: config.processingDelayMs }),
    });

    const server = await new Promise((resolve, reject) => {
      const httpServer = createApp().listen(config.port, () => resolve(httpServer));
      httpServer.once('error', reject);
    });

    let shuttingDown;
    const shutdown = () => {
      if (!shuttingDown) {
        shuttingDown = (async () => {
          await new Promise((resolve, reject) => server.close((error) => error ? reject(error) : resolve()));
          await Promise.allSettled([consumer.disconnect(), pool.end()]);
        })();
      }
      return shuttingDown;
    };

    process.once('SIGTERM', shutdown);
    process.once('SIGINT', shutdown);
    console.log(`todo-worker listening on port ${config.port}`);
    return { server, shutdown };
  } catch (error) {
    await Promise.allSettled([consumer.disconnect(), pool.end()]);
    throw error;
  }
}

if (require.main === module) {
  start().catch((error) => {
    console.error('Failed to start todo-worker:', error);
    process.exitCode = 1;
  });
}

module.exports = { createApp, createInsertValues, handleMessage, parseConfig, start };