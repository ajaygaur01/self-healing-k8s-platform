'use strict';

const crypto = require('node:crypto');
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

function parseConfig(env = process.env) {
  const brokers = (env.KAFKA_BROKERS || '').split(',').map((broker) => broker.trim()).filter(Boolean);
  const databaseUrl = env.DATABASE_URL;
  const port = Number(env.PORT || 8080);
  const errorRate = Number(env.ERROR_RATE || 0);

  if (brokers.length === 0) throw new Error('KAFKA_BROKERS is required');
  if (!databaseUrl) throw new Error('DATABASE_URL is required');
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('PORT must be an integer from 1 to 65535');
  if (!Number.isFinite(errorRate) || errorRate < 0 || errorRate > 1) throw new Error('ERROR_RATE must be between 0.0 and 1.0');

  return {
    port,
    brokers,
    kafkaTopic: env.KAFKA_TOPIC || 'todos',
    databaseUrl,
    errorRate,
  };
}

function createTodoEvent(title, id = crypto.randomUUID(), createdAt = new Date()) {
  return { id, title, createdAt: createdAt.toISOString() };
}

function createApp({ producer, pool, errorRate = 0, kafkaTopic = 'todos', logger = console }) {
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
      if (req.path !== '/healthz' && req.path !== '/metrics') {
        logger.log(JSON.stringify({ event: 'http_request', ...labels }));
      }
    });
    next();
  });
  app.use(express.json({ limit: '16kb' }));

  app.get('/healthz', (req, res) => res.status(200).json({ status: 'ok' }));
  app.get('/metrics', async (req, res, next) => {
    try {
      res.set('Content-Type', register.contentType);
      res.end(await register.metrics());
    } catch (error) {
      next(error);
    }
  });

  app.post('/todos', async (req, res) => {
    if (Math.random() < errorRate) return res.status(500).json({ error: 'simulated failure' });
    if (typeof req.body?.title !== 'string' || req.body.title.trim().length === 0) {
      return res.status(400).json({ error: 'title is required' });
    }

    const event = createTodoEvent(req.body.title.trim());
    try {
      await producer.send({
        topic: kafkaTopic,
        messages: [{ value: JSON.stringify(event) }],
      });
      return res.status(202).json(event);
    } catch (error) {
      console.error('Failed to publish todo event:', error);
      return res.status(500).json({ error: 'failed to publish todo' });
    }
  });

  app.get('/todos', async (req, res) => {
    if (Math.random() < errorRate) return res.status(500).json({ error: 'simulated failure' });
    try {
      const result = await pool.query('SELECT id, title, created_at FROM todos ORDER BY created_at DESC LIMIT 50');
      return res.status(200).json(result.rows);
    } catch (error) {
      if (error.code === '42P01') return res.status(200).json([]);
      console.error('Failed to read todos:', error);
      return res.status(500).json({ error: 'failed to read todos' });
    }
  });

  app.use((error, req, res, next) => {
    if (res.headersSent) return next(error);
    const statusCode = error instanceof SyntaxError && error.status === 400 ? 400 : 500;
    return res.status(statusCode).json({ error: statusCode === 400 ? 'invalid JSON body' : 'internal server error' });
  });

  return app;
}

async function start() {
  const config = parseConfig();
  const pool = new Pool({ connectionString: config.databaseUrl });
  const kafka = new Kafka({ clientId: 'todo-api', brokers: config.brokers });
  const producer = kafka.producer();

  try {
    await Promise.all([producer.connect(), pool.query('SELECT 1')]);
    const app = createApp({ producer, pool, errorRate: config.errorRate, kafkaTopic: config.kafkaTopic });
    const server = await new Promise((resolve, reject) => {
      const httpServer = app.listen(config.port, () => resolve(httpServer));
      httpServer.once('error', reject);
    });

    let shuttingDown;
    const shutdown = () => {
      if (!shuttingDown) {
        shuttingDown = (async () => {
          await new Promise((resolve, reject) => server.close((error) => error ? reject(error) : resolve()));
          await Promise.allSettled([producer.disconnect(), pool.end()]);
        })();
      }
      return shuttingDown;
    };

    process.once('SIGTERM', shutdown);
    process.once('SIGINT', shutdown);
    console.log(`todo-api listening on port ${config.port}`);
    return { server, shutdown };
  } catch (error) {
    await Promise.allSettled([producer.disconnect(), pool.end()]);
    throw error;
  }
}

if (require.main === module) {
  start().catch((error) => {
    console.error('Failed to start todo-api:', error);
    process.exitCode = 1;
  });
}

module.exports = { createApp, createTodoEvent, parseConfig, start };