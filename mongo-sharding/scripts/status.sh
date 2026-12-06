#!/usr/bin/env bash
# Статус шардированного кластера: шарды, реплики, счетчики.

set -euo pipefail

cd "$(dirname "$0")/.."

echo "== Шарды =="
docker compose exec -T mongos1 mongosh --port 27020 --quiet --eval '
db.adminCommand({ listShards: 1 }).shards.forEach(s => print(s._id + " -> " + s.host));
'

echo
echo "== Реплика-сет конфигурации =="
docker compose exec -T configSrv1 mongosh --port 27017 --quiet --eval '
rs.status().members.forEach(m => print(m.name + " " + m.stateStr));
'

echo
echo "== Шард shard1 =="
docker compose exec -T shard1-1 mongosh --port 27018 --quiet --eval '
rs.status().members.forEach(m => print(m.name + " " + m.stateStr));
'

echo
echo "== Шард shard2 =="
docker compose exec -T shard2-1 mongosh --port 27019 --quiet --eval '
rs.status().members.forEach(m => print(m.name + " " + m.stateStr));
'

echo
echo "== Документы =="
echo "через mongos: $(docker compose exec -T mongos1 mongosh --port 27020 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments()')"
echo "shard1-1:     $(docker compose exec -T shard1-1 mongosh --port 27018 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments()')"
echo "shard2-1:     $(docker compose exec -T shard2-1 mongosh --port 27019 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments()')"
