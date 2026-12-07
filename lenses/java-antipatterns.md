# Java patterns that caused real problems

Each item: **symptom** (what shows in the metrics), **how to confirm** and **fix**. They all appeared together in
one system and reinforced each other; check the whole list.

## 1. Isolation inherited from the application server

- **Symptom**: constant deadlocks where both sides run the same statement, with REPEATABLE READ isolation (SQL
  Server) or RS/RR (DB2). Half or all of the application login's connections at that isolation level.
- **Cause**: datasource obtained with `InitialContext.lookup` straight on the global JNDI name, without a
  `resource-ref` in `web.xml`/`ejb-jar.xml`. WebSphere applies its own default isolation, which is REPEATABLE READ
  for SQL Server and RS (read stability) for DB2.
- **Confirm**: SQL Server `sys.dm_exec_sessions.transaction_isolation_level` per `host_name` (2 = READ COMMITTED,
  3 = REPEATABLE READ); DB2 `EFFECTIVE_ISOLATION` in `MON_GET_ACTIVITY`/`MON_GET_PKG_CACHE_STMT`. In the code, look
  for `lookup("jdbc/` without `java:comp/env`.
- **Fix**: custom property `webSphereDefaultIsolationLevel = 2` on the datasource (READ COMMITTED) and, in the code,
  `setTransactionIsolation(READ_COMMITTED)` when getting the connection, so as not to depend on the server
  configuration. Requires a restart.

## 2. Several processes finalizing the same row

- **Symptom**: the same finalization `UPDATE` (batch, order, process) on both sides of the deadlock, milliseconds
  apart.
- **Cause**: each worker (MDB, thread) counts in the database what is left and, when it reaches zero, every worker
  that finished at the same time tries to finalize.
- **Fix**: the correct isolation (item 1) turns the deadlock into a short wait, as long as the UPDATE is idempotent
  (`WHERE status = 'E'`). To remove the concurrency: finalize in a single atomic statement or only from the worker
  that closed the last item.

## 3. INSERT first, duplicates detected by the error

- **Symptom**: 30–60% of an INSERT's executions end in error (Query Store `execution_type <> 0`; DB2
  `NUM_EXEC_WITH_METRICS` vs errors in the log); the check query runs exactly as many times as the errors.
- **Cause**: the application tries to write and handles the duplicate in the `catch` of the key violation.
- **Fix**: query first (by key/hash), write only if it does not exist, and keep the `catch` for the rare race. Measure
  afterwards: the query runs ~1× per receipt and the errors drop to zero; the difference shows the clients' resend
  rate.

## 4. Rollback only on SQLException

- **Symptom**: transactions open for a long time holding locks; "sleeping" sessions with
  `open_transaction_count > 0` (SQL Server) or old UOWs in `MON_GET_UNIT_OF_WORK` (DB2).
- **Cause**: `catch (SQLException e) { rollback }` — a `RuntimeException` leaves the method without a rollback and
  the connection goes back to the pool with the transaction open.
- **Fix**: `catch (Exception e)` with rollback and rethrow (Java 8 keeps the `throws` signature with precise
  rethrow); close the connection in `finally`.

## 5. A cache miss triggers a full reload

- **Symptom**: several lookup queries (companies, phones, codes, parameters) with **exactly the same number of
  executions per hour**, in the thousands; high CPU on every server at the same time.
- **Cause**: a cache method that, when a key is not found (e.g. an invalid code sent by the client), calls "reload
  everything"; and a `catch` that reloads again.
- **Confirm**: count executions per hour of each lookup query; sample the plan cache counter twice
  (`scripts/rates.sh`) to see the current rate.
- **Fix**: a missing key returns `null` and becomes a business rejection; reload only when the list is gone from the
  cache, by one thread per server (synchronized double-check). Measured result: ~90% fewer statements in the database
  and JVM CPU from ~75% to ~20%.

## 6. Expensive or broken replicated cache

- **Symptom**: CPU rising together on every node; error `DYNA0052E ... NotSerializableException`.
- **Cause**: a `DistributedMap` with push replication serializes and sends every `put` to the other nodes; large lists
  rewritten often are expensive, and non-serializable objects do not replicate.
- **Fix**: avoid rewrites (item 5), store already-indexed structures (a map by key instead of a linear search in a
  list), make the objects `Serializable`.

## 7. XML factories created on every use

- **Symptom**: thread dump with dozens of threads `Blocked` in `CompoundClassLoader.loadClass` (WebSphere), coming
  from `DocumentBuilderFactory.newInstance`, `XPathFactory`, `TransformerFactory`, `DTMManager.newInstance`. High
  connection hold time with an idle database. Strong correlation between MDB time and web service time.
- **Cause**: each `newInstance()` (and each `XPathExpression.evaluate` in Xalan) looks up the implementation in the
  application classloader, whose `loadClass` is synchronized.
- **Fix**: create the factory once; `DocumentBuilder`, `Transformer` and `XPath` per thread (`ThreadLocal`, with
  `reset()`); `Templates` for XSL. Stopgap without code changes, JVM properties:
  `-Djavax.xml.parsers.DocumentBuilderFactory=...`,
  `-Dorg.apache.xerces.xni.parser.XMLParserConfiguration=...`,
  `-Dorg.apache.xml.dtm.DTMManager=org.apache.xml.dtm.ref.DTMManagerDefault` (check the classes of the JDK in use).
  Measured: web service time from 2 s to 0.7 s with the properties alone.

## 8. Heavy work inside the ResultSet loop

- **Symptom**: threads blocked or slow inside `XxxDAO.fill...` with the connection open.
- **Cause**: mapping each row parses XML, calls a cache or another service.
- **Fix**: the DAO only copies columns; derived work happens on demand (lazy getter) and outside the loop. Note: JSON
  serializers that read fields (not getters) need the value computed before serialization.

## 9. Asynchronous concurrency larger than the pool

- **Symptom**: threads waiting for a connection right after restarts or peaks; `SIBJMSRAThreadPool` above its
  configured size ("growable" pool).
- **Cause**: high `maxConcurrency` on dozens of MDBs + a JMS thread pool that grows beyond its maximum: the MDBs take
  every connection and the web side gets none.
- **Fix**: cap the JMS pool (uncheck "Allow thread allocation beyond maximum"), reduce `maxConcurrency` per MDB and
  ensure `JMS threads + web threads ≤ pool connections`. Restart one server at a time. Separate datasources for web
  and MDBs protect the web side when the pool runs out.

## 10. Queries without an index on the main lookup

- **Symptom**: a query with few result rows reading the whole table (millions of pages per execution), high on
  latch/parallelism; or a query with `UPDLOCK` scanning another table while holding the lock and queuing the others.
- **Fix**: index on the lookup column (with INCLUDE of the columns read). Measured: 1.5 million pages → 18; 47 s →
  3 ms. On SQL Server Standard the creation is offline: do it at a quiet time.

## 11. Forgotten database maintenance

Purges in a single transaction (they lock the table; every night at the same time), `@@ERROR` checks after
`SET @x = @@ROWCOUNT` (always zero), procedures without `XACT_ABORT`, stopped log backups (log growing),
CHECKDB/IndexOptimize jobs failing for weeks, synchronous statistics on huge tables,
`cost threshold for parallelism = 5`. On DB2: `locktimeout = -1` (infinite wait), `mon_req_metrics = NONE` (no
per-connection lock metrics), no deadlock history.
