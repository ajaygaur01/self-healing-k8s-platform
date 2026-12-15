'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createInsertValues, parseConfig } = require('./index');

test('parseConfig splits brokers and reads worker defaults and delay', () => {
  const config = parseConfig({
    KAFKA_BROKERS: 'broker-a:9092,broker-b:9092',
    DATABASE_URL: 'postgresql://user:pass@db/todos',
    PROCESSING_DELAY_MS: '25',
  });

  assert.deepEqual(config.brokers, ['broker-a:9092', 'broker-b:9092']);
  assert.equal(config.port, 8081);
  assert.equal(config.kafkaTopic, 'todos');
  assert.equal(config.processingDelayMs, 25);
});

test('createInsertValues maps a Kafka todo event to database parameters', () => {
  const values = createInsertValues({
    id: 'todo-1',
    title: 'Write tests',
    createdAt: '2026-01-02T03:04:05.000Z',
  });

  assert.equal(values[0], 'todo-1');
  assert.equal(values[1], 'Write tests');
  assert.equal(values[2].toISOString(), '2026-01-02T03:04:05.000Z');
});