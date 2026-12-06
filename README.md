# Мобильный мир: проектная работа спринта 4

Онлайн-магазин аксессуаров для смартфонов упал в "черную пятницу": один инстанс API и одна нода MongoDB не выдержали поток, заказы потерялись.

Здесь решение задачи: шардирование и репликация MongoDB, кеш Redis, горизонтальное масштабирование приложения, CDN для статики и план перевода потока заказов в Cassandra.

## Запуск

```bash
cd sharding-repl-cache
docker compose up -d
./scripts/init.sh
```

Нужен Docker с Compose v2. Четырнадцать контейнеров занимают около 1,6 ГБ памяти сразу после инициализации, под нагрузкой кеши MongoDB растут: практично исходить из 4 ГБ свободной памяти и двух процессоров. Наружу опубликован только порт 8080.

Пока не выполнен `init.sh`, роутеры `mongos` показываются в состоянии `unhealthy`: им нечего читать, пока реплика-сет конфигурации не создан. После инициализации все сервисы здоровы.

## Что должно быть видно

Приложение: http://localhost:8080

```json
{
  "mongo_topology_type": "Sharded",
  "mongo_is_mongos": true,
  "collections": { "helloDoc": { "documents_count": 1000 } },
  "shards": {
    "shard1": "shard1/shard1-1:27018,shard1-2:27018,shard1-3:27018",
    "shard2": "shard2/shard2-1:27019,shard2-2:27019,shard2-3:27019"
  },
  "cache_enabled": true,
  "status": "OK"
}
```

Документация API: http://localhost:8080/docs

Кеш: первый вызов около секунды из-за задержки в приложении, второй должен быть быстрее 0,1 секунды.

```bash
curl -s -o /dev/null -w 'первый: %{time_total}\n' localhost:8080/helloDoc/users
curl -s -o /dev/null -w 'второй: %{time_total}\n' localhost:8080/helloDoc/users
```

Счетчики по шардам и состав реплик:

```bash
cd sharding-repl-cache
./scripts/status.sh
```

Ожидается 492 документа на узлах `shard1` и 508 на узлах `shard2`: хэшированный ключ делит тысячу документов примерно пополам, внутри шарда все три узла хранят одну и ту же копию.

## Артефакты

- Итоговый стенд: [sharding-repl-cache](sharding-repl-cache/README.md), его проверяет ревьюер.
- Этапы: [mongo-sharding](mongo-sharding/README.md) и [mongo-sharding-repl](mongo-sharding-repl/README.md).
- Схема решения: [schema.drawio](schema.drawio), пять страниц по этапам; итоговая - [schema-5-cdn.png](schema-5-cdn.png).
- Архитектурный документ по заданиям 7-10: [ARCHITECTURE.md](ARCHITECTURE.md).

## Повторный запуск с нуля

```bash
cd sharding-repl-cache
docker compose down -v
docker compose up -d
./scripts/init.sh
```
