#!/usr/bin/env bash
# Инициализация шардированного кластера с репликацией.
# Каждый шард - реплика-сет из трех узлов. Скрипт идемпотентен.

set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG_PORT=27017
SHARD1_PORT=27018
SHARD2_PORT=27019
MONGOS_PORT=27020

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
  for attempt in $(seq 1 90); do
    if mongo_exec "$service" "$port" 'rs.status().members.some(m => m.stateStr === "PRIMARY")' 2>/dev/null | grep -q true; then
      return 0
    fi
    sleep 2
  done
  echo "В реплика-сете ${service} нет primary" >&2
  return 1
}

echo "1/7. Ждем ноды MongoDB"
wait_ready configSrv1 "$CONFIG_PORT"
wait_ready configSrv2 "$CONFIG_PORT"
wait_ready configSrv3 "$CONFIG_PORT"
for node in shard1-1 shard1-2 shard1-3; do wait_ready "$node" "$SHARD1_PORT"; done
for node in shard2-1 shard2-2 shard2-3; do wait_ready "$node" "$SHARD2_PORT"; done

echo "2/7. Реплика-сет конфигурации"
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

echo "3/7. Реплика-сет shard1"
mongo_exec shard1-1 "$SHARD1_PORT" '
try { rs.status() } catch (e) {
  rs.initiate({
    _id: "shard1",
    members: [
      { _id: 0, host: "shard1-1:27018" },
      { _id: 1, host: "shard1-2:27018" },
      { _id: 2, host: "shard1-3:27018" }
    ]
  })
}
'
wait_primary shard1-1 "$SHARD1_PORT"

echo "4/7. Реплика-сет shard2"
mongo_exec shard2-1 "$SHARD2_PORT" '
try { rs.status() } catch (e) {
  rs.initiate({
    _id: "shard2",
    members: [
      { _id: 0, host: "shard2-1:27019" },
      { _id: 1, host: "shard2-2:27019" },
      { _id: 2, host: "shard2-3:27019" }
    ]
  })
}
'
wait_primary shard2-1 "$SHARD2_PORT"

echo "5/7. Ожидание реплик в каждом шарде"
for service in shard1-1 shard2-1; do
  port=$([ "$service" = "shard1-1" ] && echo "$SHARD1_PORT" || echo "$SHARD2_PORT")
  for attempt in $(seq 1 60); do
    secondaries=$(docker compose exec -T "$service" mongosh --port "$port" --quiet \
      --eval 'rs.status().members.filter(m => m.stateStr === "SECONDARY").length' 2>/dev/null || echo 0)
    if [ "${secondaries:-0}" -ge 2 ]; then break; fi
    sleep 2
  done
done

echo "6/7. Регистрация шардов и включение шардирования"
wait_ready mongos1 "$MONGOS_PORT"
mongo_exec mongos1 "$MONGOS_PORT" '
const known = db.adminCommand({ listShards: 1 }).shards.map(s => s._id);
if (!known.includes("shard1")) sh.addShard("shard1/shard1-1:27018,shard1-2:27018,shard1-3:27018");
if (!known.includes("shard2")) sh.addShard("shard2/shard2-1:27019,shard2-2:27019,shard2-3:27019");
sh.enableSharding("somedb");
try {
  sh.shardCollection("somedb.helloDoc", { name: "hashed" });
} catch (e) {
  if (!/already/i.test(e.message)) throw e;
}
'

echo "7/7. Наполнение коллекции"
mongo_exec mongos1 "$MONGOS_PORT" '
const target = db.getSiblingDB("somedb").helloDoc;
if (target.countDocuments({}) === 0) {
  for (let i = 0; i < 1000; i++) target.insertOne({ age: i, name: "ly" + i });
}
'

echo
echo "Документов через mongos: $(mongo_exec mongos1 "$MONGOS_PORT" 'db.getMongo().setReadPref("secondaryPreferred"); db.getSiblingDB("somedb").helloDoc.countDocuments()')"
for i in 1 2 3; do
  echo "Документов на shard1-${i}:   $(mongo_exec "shard1-${i}" "$SHARD1_PORT" 'db.getMongo().setReadPref("secondaryPreferred"); db.getSiblingDB("somedb").helloDoc.countDocuments()')"
done
for i in 1 2 3; do
  echo "Документов на shard2-${i}:   $(mongo_exec "shard2-${i}" "$SHARD2_PORT" 'db.getMongo().setReadPref("secondaryPreferred"); db.getSiblingDB("somedb").helloDoc.countDocuments()')"
done
echo
echo "Готово. Проверьте приложение: http://localhost:8080"
