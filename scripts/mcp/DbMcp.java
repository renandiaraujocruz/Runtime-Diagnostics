///usr/bin/env jbang "$0" "$@" ; exit $?
//JAVA 17+
//DEPS com.fasterxml.jackson.core:jackson-databind:2.18.2
//DEPS com.microsoft.sqlserver:mssql-jdbc:12.8.1.jre11
//DEPS com.ibm.db2:jcc:11.5.9.0
//DEPS org.postgresql:postgresql:42.7.4

// Read-only MCP server (stdio) of the runtime-diagnostics skill: every configured connection, every database
// and schema the login reaches, in one server. Started by scripts/mcp/launch.{ps1,sh}, which reads the
// passwords from the system credential store and passes them only to this process
// (RD_PASSWORD_<CONNECTION>, uppercase, "-" -> "_").
//
// Configuration (no secrets): RD_CONNECTIONS = path of connections.json
//   {"connections": {"<name>": {"type": "sqlserver|db2|postgresql", "host": "...", "port": 1433, "user": "...",
//     "database": "<default>", "databases": ["<db2: every database of the instance>"], "ssl": "disable|require|verify"}}}
// Optional: RD_QUERY_TIMEOUT (seconds, default 60), RD_MAX_ROWS (cap, default 5000).
//
// Read-only in three layers: only SELECT/WITH/VALUES without write keywords, read-only connection, and
// rollback after every call. The real boundary is a login without write permission.

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.regex.Pattern;

public class DbMcp {
    static final ObjectMapper M = new ObjectMapper();
    static final PrintStream OUT = new PrintStream(new FileOutputStream(FileDescriptor.out), false, StandardCharsets.UTF_8);
    static final int TIMEOUT = intEnv("RD_QUERY_TIMEOUT", 60);
    static final int MAX_ROWS = intEnv("RD_MAX_ROWS", 5000);
    static final Pattern WRITE = Pattern.compile(
        "\\b(INSERT|UPDATE|DELETE|MERGE|UPSERT|DROP|ALTER|CREATE|TRUNCATE|RENAME|GRANT|REVOKE|EXEC|EXECUTE|CALL|"
        + "INTO|SET|USE|DECLARE|COMMIT|ROLLBACK|SAVEPOINT|LOCK|REORG|RUNSTATS|LOAD|IMPORT|BACKUP|RESTORE|SHUTDOWN|"
        + "KILL|DBCC|BULK|OPENROWSET|OPENQUERY|OPENDATASOURCE|WAITFOR|COPY|VACUUM|ANALYZE|REFRESH|NEXTVAL|SETVAL)\\b",
        Pattern.CASE_INSENSITIVE);

    static JsonNode connections;
    static final Map<String, Connection> pool = new HashMap<>();
    static volatile Statement running;

    public static void main(String[] args) throws Exception {
        System.setOut(System.err); // drivers and libraries never write on the protocol channel
        String cfg = System.getenv("RD_CONNECTIONS");
        connections = cfg != null && Files.exists(Path.of(cfg))
            ? M.readTree(Files.readString(Path.of(cfg))).path("connections") : M.createObjectNode();
        ExecutorService worker = Executors.newSingleThreadExecutor(r -> { Thread t = new Thread(r, "query"); t.setDaemon(true); return t; });
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
        String line;
        while ((line = in.readLine()) != null) {
            if (line.isBlank()) continue;
            JsonNode msg;
            try { msg = M.readTree(line); } catch (Exception e) { send(error(null, -32700, "parse error")); continue; }
            String method = msg.path("method").asText("");
            JsonNode id = msg.get("id");
            if (id == null) { // notification
                if (method.equals("notifications/cancelled") && running != null) {
                    try { running.cancel(); } catch (SQLException ignored) { }
                }
                continue;
            }
            switch (method) {
                case "initialize" -> send(result(id, initialize(msg.path("params"))));
                case "ping" -> send(result(id, M.createObjectNode()));
                case "tools/list" -> send(result(id, M.createObjectNode().set("tools", tools())));
                case "tools/call" -> worker.submit(() -> send(result(id, call(msg.path("params")))));
                default -> send(error(id, -32601, "method not found: " + method));
            }
        }
        worker.shutdown(); // stdin closed: finish what was asked, then leave
        worker.awaitTermination(TIMEOUT + 5, TimeUnit.SECONDS);
        synchronized (pool) { pool.values().forEach(c -> { try { c.close(); } catch (SQLException ignored) { } }); }
    }

    // ---------- protocol ----------
    static synchronized void send(JsonNode n) { OUT.println(n.toString()); OUT.flush(); }
    static ObjectNode result(JsonNode id, JsonNode r) { ObjectNode o = M.createObjectNode().put("jsonrpc", "2.0"); o.set("id", id); o.set("result", r); return o; }
    static ObjectNode error(JsonNode id, int code, String text) {
        ObjectNode o = M.createObjectNode().put("jsonrpc", "2.0"); o.set("id", id);
        o.putObject("error").put("code", code).put("message", text); return o;
    }

    static JsonNode initialize(JsonNode params) {
        ObjectNode r = M.createObjectNode();
        r.put("protocolVersion", params.path("protocolVersion").asText("2025-06-18"));
        r.putObject("capabilities").putObject("tools").put("listChanged", false);
        r.putObject("serverInfo").put("name", "runtime-diagnostics-db").put("version", "1.0.0");
        r.put("instructions", "Read-only access to the configured database connections. Start with list_connections; "
            + "each connection covers every database and schema its login can reach (list_databases, list_schemas). "
            + "Only single SELECT/WITH/VALUES statements run; every call is rolled back.");
        return r;
    }

    static ArrayNode tools() {
        ArrayNode t = M.createArrayNode();
        t.add(tool("list_connections", "Configured connections: name, product, host, login, default database and known databases.", Map.of(), List.of()));
        t.add(tool("list_databases", "Databases of a connection the login can open (SQL Server and PostgreSQL ask the server; DB2 lists the configured databases of the instance).",
            Map.of("connection", str("Connection name")), List.of("connection")));
        t.add(tool("list_schemas", "Schemas of a database.", Map.of("connection", str("Connection name"), "database", str("Database (default: the connection's)"),
            "include_system", Map.of("type", "boolean", "description", "Include system schemas (default false)")), List.of("connection")));
        t.add(tool("list_tables", "Tables, views, aliases and nicknames of a database, every schema unless one is given.", Map.of("connection", str("Connection name"),
            "database", str("Database (default: the connection's)"), "schema", str("Schema (optional)"), "name_pattern", str("LIKE pattern for the name, e.g. %ORDER% (optional)"),
            "limit", Map.of("type", "integer", "description", "Maximum entries (default 500)")), List.of("connection")));
        t.add(tool("describe_table", "Columns of a table or view, with the primary key.", Map.of("connection", str("Connection name"),
            "database", str("Database (default: the connection's)"), "schema", str("Schema (recommended)"), "table", str("Table or view name")), List.of("connection", "table")));
        t.add(tool("query", "Runs ONE read-only statement (SELECT, WITH or VALUES) and returns {columns, rows, truncated}. "
            + "Write a bounded query (time window, TOP/FETCH FIRST). Other databases of the same SQL Server can be reached with three-part names.",
            Map.of("connection", str("Connection name"), "database", str("Database (default: the connection's)"), "sql", str("The statement"),
                "max_rows", Map.of("type", "integer", "description", "Rows to return (default 500, maximum " + MAX_ROWS + ")")), List.of("connection", "sql")));
        return t;
    }
    static Map<String, Object> str(String d) { return Map.of("type", "string", "description", d); }
    static ObjectNode tool(String name, String desc, Map<String, Object> props, List<String> required) {
        ObjectNode o = M.createObjectNode().put("name", name).put("description", desc);
        ObjectNode s = o.putObject("inputSchema").put("type", "object");
        s.set("properties", M.valueToTree(new TreeMap<>(props)));
        s.set("required", M.valueToTree(required));
        s.put("additionalProperties", false);
        o.putObject("annotations").put("readOnlyHint", true).put("destructiveHint", false).put("openWorldHint", false);
        return o;
    }

    static JsonNode call(JsonNode params) {
        String name = params.path("name").asText();
        JsonNode a = params.path("arguments");
        ObjectNode r = M.createObjectNode();
        try {
            JsonNode out = switch (name) {
                case "list_connections" -> listConnections();
                case "list_databases" -> listDatabases(a);
                case "list_schemas" -> listSchemas(a);
                case "list_tables" -> listTables(a);
                case "describe_table" -> describeTable(a);
                case "query" -> query(a);
                default -> throw new IllegalArgumentException("unknown tool: " + name);
            };
            r.putArray("content").addObject().put("type", "text").put("text", out.toString());
            r.put("isError", false);
        } catch (Exception e) {
            String text = e instanceof SQLException s ? "SQL error " + s.getErrorCode() + " (" + s.getSQLState() + "): " + s.getMessage() : e.getMessage();
            r.putArray("content").addObject().put("type", "text").put("text", text == null ? e.toString() : text);
            r.put("isError", true);
        }
        return r;
    }

    // ---------- connections ----------
    static JsonNode conf(String name) {
        if (name == null || name.isBlank()) throw new IllegalArgumentException("connection is required (see list_connections)");
        JsonNode c = connections.get(name);
        if (c == null) throw new IllegalArgumentException("unknown connection: " + name + " (see list_connections)");
        return c;
    }
    static String type(JsonNode c) { return c.path("type").asText(); }
    static String db(JsonNode c, JsonNode a) {
        String d = a.path("database").asText("");
        return d.isBlank() ? c.path("database").asText("") : d;
    }

    static Connection open(String name, String database) throws SQLException {
        JsonNode c = conf(name);
        String key = name + "/" + database.toLowerCase(Locale.ROOT);
        synchronized (pool) {
            Connection cn = pool.get(key);
            if (cn != null) {
                try { if (cn.isValid(5)) return cn; } catch (SQLException ignored) { }
                try { cn.close(); } catch (SQLException ignored) { }
                pool.remove(key);
            }
            String env = "RD_PASSWORD_" + name.toUpperCase(Locale.ROOT).replaceAll("[^A-Z0-9]", "_");
            String password = System.getenv(env);
            if (password == null) throw new IllegalStateException("no password for connection " + name
                + ": store it with connection.sh/connection.ps1 add and restart the client");
            Properties p = new Properties();
            p.setProperty("user", c.path("user").asText());
            p.setProperty("password", password);
            String host = c.path("host").asText(), ssl = c.path("ssl").asText("disable");
            int port = c.path("port").asInt();
            String url = switch (type(c)) {
                case "sqlserver" -> {
                    p.setProperty("encrypt", ssl.equals("disable") ? "false" : "true");
                    p.setProperty("trustServerCertificate", ssl.equals("verify") ? "false" : "true");
                    p.setProperty("applicationName", "runtime-diagnostics");
                    p.setProperty("loginTimeout", "15");
                    p.setProperty("applicationIntent", "ReadOnly");
                    yield "jdbc:sqlserver://" + host + ":" + port + (database.isBlank() ? "" : ";databaseName=" + database);
                }
                case "db2" -> {
                    if (database.isBlank()) throw new IllegalArgumentException("DB2: give the database (see list_databases)");
                    if (!ssl.equals("disable")) p.setProperty("sslConnection", "true");
                    p.setProperty("clientProgramName", "runtime-diagnostics");
                    p.setProperty("loginTimeout", "15");
                    p.setProperty("retrieveMessagesFromServerOnGetMessage", "true");
                    yield "jdbc:db2://" + host + ":" + port + "/" + database;
                }
                case "postgresql" -> {
                    p.setProperty("sslmode", switch (ssl) { case "require" -> "require"; case "verify" -> "verify-full"; default -> "disable"; });
                    p.setProperty("ApplicationName", "runtime-diagnostics");
                    p.setProperty("connectTimeout", "15");
                    yield "jdbc:postgresql://" + host + ":" + port + "/" + (database.isBlank() ? "postgres" : database);
                }
                default -> throw new IllegalArgumentException("unsupported type " + type(c) + " in connection " + name);
            };
            cn = DriverManager.getConnection(url, p);
            cn.setReadOnly(true);
            cn.setAutoCommit(false);
            pool.put(key, cn);
            return cn;
        }
    }

    static void done(Connection cn) { try { cn.rollback(); } catch (SQLException ignored) { } }

    // ---------- tools ----------
    static JsonNode listConnections() {
        ArrayNode list = M.createArrayNode();
        connections.fields().forEachRemaining(e -> {
            JsonNode c = e.getValue();
            ObjectNode o = list.addObject().put("connection", e.getKey()).put("type", type(c))
                .put("server", c.path("host").asText() + ":" + c.path("port").asInt()).put("user", c.path("user").asText())
                .put("default_database", c.path("database").asText(""));
            if (c.has("databases")) o.set("databases", c.get("databases"));
        });
        return list;
    }

    static JsonNode listDatabases(JsonNode a) throws SQLException {
        String name = a.path("connection").asText();
        JsonNode c = conf(name);
        if (type(c).equals("db2")) {
            ArrayNode r = M.createArrayNode();
            Set<String> seen = new LinkedHashSet<>();
            if (!c.path("database").asText("").isBlank()) seen.add(c.path("database").asText().toUpperCase(Locale.ROOT));
            c.path("databases").forEach(d -> seen.add(d.asText().toUpperCase(Locale.ROOT)));
            seen.forEach(r::add);
            ObjectNode o = M.createObjectNode(); o.set("databases", r);
            o.put("note", "DB2 opens one connection per database; this is the configured list for the instance.");
            return o;
        }
        String sql = type(c).equals("sqlserver")
            ? "SELECT name AS database_name, state_desc AS state FROM sys.databases WHERE HAS_DBACCESS(name) = 1 ORDER BY name"
            : "SELECT datname AS database_name FROM pg_database WHERE datallowconn AND has_database_privilege(datname, 'CONNECT') ORDER BY 1";
        return run(open(name, db(c, a)), sql, 1000);
    }

    static final Set<String> SYSTEM_SCHEMAS = Set.of("SYS", "INFORMATION_SCHEMA", "GUEST", "NULLID", "SQLJ", "PG_CATALOG", "PG_TOAST");
    static boolean system(String s) {
        String u = s.toUpperCase(Locale.ROOT);
        return SYSTEM_SCHEMAS.contains(u) || u.startsWith("SYS") || u.startsWith("DB_") || u.startsWith("PG_TEMP") || u.startsWith("PG_TOAST");
    }

    static JsonNode listSchemas(JsonNode a) throws SQLException {
        String name = a.path("connection").asText();
        JsonNode c = conf(name);
        Connection cn = open(name, db(c, a));
        try (ResultSet rs = cn.getMetaData().getSchemas()) {
            ArrayNode r = M.createArrayNode();
            boolean all = a.path("include_system").asBoolean(false);
            while (rs.next()) { String s = rs.getString("TABLE_SCHEM").trim(); if (all || !system(s)) r.add(s); }
            return r;
        } finally { done(cn); }
    }

    static JsonNode listTables(JsonNode a) throws SQLException {
        String name = a.path("connection").asText();
        JsonNode c = conf(name);
        String database = db(c, a);
        Connection cn = open(name, database);
        int limit = Math.min(Math.max(a.path("limit").asInt(500), 1), MAX_ROWS);
        String schema = blankToNull(a.path("schema").asText(null));
        String pattern = Optional.ofNullable(blankToNull(a.path("name_pattern").asText(null))).orElse("%");
        if (type(c).equals("db2")) { schema = schema == null ? null : schema.toUpperCase(Locale.ROOT); pattern = pattern.toUpperCase(Locale.ROOT); }
        String catalog = type(c).equals("sqlserver") && !database.isBlank() ? database : null;
        try (ResultSet rs = cn.getMetaData().getTables(catalog, schema, pattern, null)) { // every type: DB2 nicknames, aliases, MQTs
            ArrayNode rows = M.createArrayNode();
            boolean truncated = false;
            while (rs.next()) {
                String s = rs.getString("TABLE_SCHEM"), kind = String.valueOf(rs.getString("TABLE_TYPE"));
                if (kind.contains("SYSTEM") || kind.contains("TEMPORARY")) continue;
                if (schema == null && s != null && system(s.trim())) continue;
                if (rows.size() >= limit) { truncated = true; break; }
                rows.addArray().add(s == null ? null : s.trim()).add(rs.getString("TABLE_NAME")).add(rs.getString("TABLE_TYPE"));
            }
            ObjectNode o = M.createObjectNode();
            o.set("columns", M.valueToTree(List.of("schema", "name", "type")));
            o.set("rows", rows);
            o.put("truncated", truncated);
            return o;
        } finally { done(cn); }
    }

    static JsonNode describeTable(JsonNode a) throws SQLException {
        String name = a.path("connection").asText();
        JsonNode c = conf(name);
        String database = db(c, a);
        Connection cn = open(name, database);
        String schema = blankToNull(a.path("schema").asText(null)), table = a.path("table").asText();
        if (type(c).equals("db2")) { schema = schema == null ? null : schema.toUpperCase(Locale.ROOT); table = table.toUpperCase(Locale.ROOT); }
        String catalog = type(c).equals("sqlserver") && !database.isBlank() ? database : null;
        DatabaseMetaData md = cn.getMetaData();
        try {
            ArrayNode rows = M.createArrayNode();
            Set<String> schemas = new LinkedHashSet<>();
            try (ResultSet rs = md.getColumns(catalog, schema, table, null)) {
                while (rs.next()) {
                    String s = rs.getString("TABLE_SCHEM"); schemas.add(s == null ? "" : s.trim());
                    rows.addArray().add(s == null ? null : s.trim()).add(rs.getString("COLUMN_NAME")).add(rs.getString("TYPE_NAME"))
                        .add(rs.getInt("COLUMN_SIZE")).add("YES".equals(rs.getString("IS_NULLABLE"))).add(rs.getString("COLUMN_DEF"));
                }
            }
            if (rows.isEmpty()) throw new IllegalArgumentException("table not found: " + (schema == null ? "" : schema + ".") + table);
            ArrayNode pk = M.createArrayNode();
            if (schemas.size() == 1) {
                try (ResultSet rs = md.getPrimaryKeys(catalog, blankToNull(schemas.iterator().next()), table)) {
                    while (rs.next()) pk.add(rs.getString("COLUMN_NAME"));
                }
            }
            ObjectNode o = M.createObjectNode();
            o.set("columns", M.valueToTree(List.of("schema", "column", "type", "size", "nullable", "default")));
            o.set("rows", rows);
            o.set("primary_key", pk);
            if (schemas.size() > 1) o.put("note", "the name exists in several schemas: " + schemas + "; give schema");
            return o;
        } finally { done(cn); }
    }

    static JsonNode query(JsonNode a) throws SQLException {
        String name = a.path("connection").asText();
        JsonNode c = conf(name);
        String sql = a.path("sql").asText("").strip();
        while (sql.endsWith(";")) sql = sql.substring(0, sql.length() - 1).strip();
        checkReadOnly(sql);
        int max = Math.min(Math.max(a.path("max_rows").asInt(500), 1), MAX_ROWS);
        return run(open(name, db(c, a)), sql, max);
    }

    static JsonNode run(Connection cn, String sql, int max) throws SQLException {
        try (Statement st = cn.createStatement()) {
            running = st;
            st.setQueryTimeout(TIMEOUT);
            st.setMaxRows(max + 1);
            try (ResultSet rs = st.executeQuery(sql)) {
                ResultSetMetaData md = rs.getMetaData();
                int n = md.getColumnCount();
                ArrayNode cols = M.createArrayNode();
                for (int i = 1; i <= n; i++) cols.add(md.getColumnLabel(i));
                ArrayNode rows = M.createArrayNode();
                boolean truncated = false;
                while (rs.next()) {
                    if (rows.size() >= max) { truncated = true; break; }
                    ArrayNode row = rows.addArray();
                    for (int i = 1; i <= n; i++) row.add(value(rs, i));
                }
                ObjectNode o = M.createObjectNode();
                o.set("columns", cols); o.set("rows", rows); o.put("truncated", truncated);
                return o;
            }
        } finally { running = null; done(cn); }
    }

    static JsonNode value(ResultSet rs, int i) throws SQLException {
        Object v = rs.getObject(i);
        if (v == null) return M.nullNode();
        if (v instanceof Clob clob) { long len = clob.length(); String s = clob.getSubString(1, (int) Math.min(len, 32000)); return M.getNodeFactory().textNode(len > 32000 ? s + "…" : s); }
        if (v instanceof SQLXML x) return M.getNodeFactory().textNode(x.getString());
        if (v instanceof Blob b) return M.getNodeFactory().textNode("<binary " + b.length() + " bytes>");
        if (v instanceof byte[] b) return M.getNodeFactory().textNode(b.length <= 64 ? "0x" + HexFormat.of().formatHex(b) : "<binary " + b.length + " bytes>");
        if (v instanceof Number || v instanceof Boolean) return M.valueToTree(v);
        if (v instanceof String s) return M.getNodeFactory().textNode(s.stripTrailing());
        return M.getNodeFactory().textNode(v.toString());
    }

    // ---------- read-only guard ----------
    static void checkReadOnly(String sql) {
        if (sql.isEmpty()) throw new IllegalArgumentException("sql is required");
        String code = stripLiterals(sql);
        if (code.contains(";")) throw new IllegalArgumentException("one statement per call");
        String head = code.stripLeading().replaceFirst("^\\(+\\s*", "");
        String first = head.split("\\s+", 2)[0].toUpperCase(Locale.ROOT);
        if (!Set.of("SELECT", "WITH", "VALUES").contains(first))
            throw new IllegalArgumentException("read-only: only SELECT, WITH or VALUES (got " + first + ")");
        var m = WRITE.matcher(code);
        if (m.find()) throw new IllegalArgumentException("read-only: keyword " + m.group(1).toUpperCase(Locale.ROOT) + " is not allowed");
    }

    // Removes comments, string literals and quoted identifiers, so keywords inside them do not count.
    static String stripLiterals(String s) {
        StringBuilder b = new StringBuilder(s.length());
        int i = 0, n = s.length();
        while (i < n) {
            char ch = s.charAt(i);
            if (ch == '-' && i + 1 < n && s.charAt(i + 1) == '-') { while (i < n && s.charAt(i) != '\n') i++; b.append(' '); }
            else if (ch == '/' && i + 1 < n && s.charAt(i + 1) == '*') { int e = s.indexOf("*/", i + 2); i = e < 0 ? n : e + 2; b.append(' '); }
            else if (ch == '\'' || ch == '"' || ch == '[') {
                char close = ch == '[' ? ']' : ch;
                i++;
                while (i < n) { if (s.charAt(i) == close) { if (i + 1 < n && s.charAt(i + 1) == close) { i += 2; continue; } break; } i++; }
                i++; b.append(ch == '\'' ? " '' " : " x ");
            } else { b.append(ch); i++; }
        }
        return b.toString();
    }

    static String blankToNull(String s) { return s == null || s.isBlank() ? null : s; }
    static int intEnv(String k, int d) { try { return Integer.parseInt(System.getenv(k)); } catch (Exception e) { return d; } }
}
