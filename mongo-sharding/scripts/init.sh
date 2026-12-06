#!/usr/bin/env bash
# Инициализация шардированного кластера MongoDB.
# Скрипт идемпотентен: повторный запуск не ломает реплики и не дублирует данные.

set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG_PORT=27017
SHARD1_PORT=27018
SHARD2_PORT=27019
MONGOS_PORT=27020
SHARD1_HOSTS="shard1/shard1-1:27018"
SHARD2_HOSTS="shard2/shard2-1:27019"

mongo_exec() {
  local service="$1" port="$2" script="$3"
  docker compose exec -T "$service" mongosh --port "$port" --quiet --eval "$script"
}

wait_ready() {
  local service="$1" port="$2"
  local attempt
  for attempt in $(seq 1 90); do
    if docker compose exec -T "$service" mongosh --port "$port" --quiet \
        --eval 'db.adminCommand({ping: 1}).ok' >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  echo "Сервис ${service}:${port} не отвечает" >&2
  return 1
}

wait_primary() {
  local service="$1" port="$2"
  local attempt
  for attempt in $(seq 1 60); do
    if mongo_exec "$service" "$port" 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true; then
      return 0
    fi
    sleep 2
  done
  echo "Не дождались primary на ${service}:${port}" >&2
  return 1
}

echo "1/6. Ждем ноды MongoDB"
wait_ready configSrv1 "$CONFIG_PORT"
wait_ready configSrv2 "$CONFIG_PORT"
wait_ready configSrv3 "$CONFIG_PORT"
wait_ready shard1-1 "$SHARD1_PORT"
wait_ready shard2-1 "$SHARD2_PORT"

echo "2/6. Реплика-сет конфигурации"
mongo_exec configSrv1 "$CONFIG_PORT" '
try { rs.status() } catch (e) {
  rs.initiate({
    _id: "config_server",
    configsvr: true,
    members: [
      { _id: 0, host: "configSrv1:27017" },
      { _id: 1, host: "configSrv2:27017" },
      { _id: 2, host: "configSrv3:27017" }
    ]
  })
}
'
wait_primary configSrv1 "$CONFIG_PORT"

echo "3/6. Реплика-сет shard1"
mongo_exec shard1-1 "$SHARD1_PORT" '
try { rs.status() } catch (e) {
  rs.initiate({ _id: "shard1", members: [ { _id: 0, host: "shard1-1:27018" } ] })
}
'
wait_primary shard1-1 "$SHARD1_PORT"

echo "4/6. Реплика-сет shard2"
mongo_exec shard2-1 "$SHARD2_PORT" '
try { rs.status() } catch (e) {
  rs.initiate({ _id: "shard2", members: [ { _id: 0, host: "shard2-1:27019" } ] })
}
'
wait_primary shard2-1 "$SHARD2_PORT"

echo "5/6. Регистрация шардов и включение шардирования"
wait_ready mongos1 "$MONGOS_PORT"
mongo_exec mongos1 "$MONGOS_PORT" '
const known = db.adminCommand({ listShards: 1 }).shards.map(s => s._id);
if (!known.includes("shard1")) sh.addShard("shard1/shard1-1:27018");
if (!known.includes("shard2")) sh.addShard("shard2/shard2-1:27019");
sh.enableSharding("somedb");
try {
  sh.shardCollection("somedb.helloDoc", { name: "hashed" });
} catch (e) {
  if (!/already/i.test(e.message)) throw e;
}
'

echo "6/6. Наполнение коллекции"
mongo_exec mongos1 "$MONGOS_PORT" '
const target = db.getSiblingDB("somedb").helloDoc;
const have = target.countDocuments({});
for (let i = have; i < 1000; i++) target.insertOne({ age: i, name: "ly" + i });
'

echo
echo "Документов через mongos: $(mongo_exec mongos1 "$MONGOS_PORT" 'db.getSiblingDB("somedb").helloDoc.countDocuments()')"
echo "Документов на shard1-1:   $(mongo_exec shard1-1 "$SHARD1_PORT" 'db.getSiblingDB("somedb").helloDoc.countDocuments()')"
echo "Документов на shard2-1:   $(mongo_exec shard2-1 "$SHARD2_PORT" 'db.getSiblingDB("somedb").helloDoc.countDocuments()')"
echo
echo "Готово. Проверьте приложение: http://localhost:8080"
