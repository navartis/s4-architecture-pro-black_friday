#!/usr/bin/env bash
# Статус стенда: шарды, состав реплик, счетчики по узлам.

set -euo pipefail

cd "$(dirname "$0")/.."

count() {
  local service="$1" port="$2"
  docker compose exec -T "$service" mongosh --port "$port" --quiet \
    --eval 'db.getMongo().setReadPref("secondaryPreferred"); db.getSiblingDB("somedb").helloDoc.countDocuments()'
}

echo "== Шарды =="
docker compose exec -T mongos1 mongosh --port 27020 --quiet --eval '
db.adminCommand({ listShards: 1 }).shards.forEach(s => print(s._id + " -> " + s.host));
'

echo
echo "== Реплика-сет конфигурации =="
docker compose exec -T configSrv1 mongosh --port 27017 --quiet --eval '
rs.status().members.forEach(m => print(m.name + " " + m.stateStr));
'

for shard in 1 2; do
  echo
  echo "== Шард shard${shard} =="
  docker compose exec -T "shard${shard}-1" mongosh --port "2701$((7 + shard))" --quiet --eval '
rs.status().members.forEach(m => print(m.name + " " + m.stateStr));
'
done

echo
echo "== Документы =="
echo "через mongos: $(count mongos1 27020)"
for i in 1 2 3; do echo "shard1-${i}:     $(count "shard1-${i}" 27018)"; done
for i in 1 2 3; do echo "shard2-${i}:     $(count "shard2-${i}" 27019)"; done
