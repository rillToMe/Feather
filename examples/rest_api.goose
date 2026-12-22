import feather from "../src";
import os;
import std;

let MAX_USERS = 8;

struct UserRecord {
    id: i32,
    name: u8[..32],
    email: u8[..64],
    active: bool
}

var users: UserRecord[..MAX_USERS] = [];
var next_user_id: i32 = 1;

fn is_safe_text(value: const u8[:], max_len: i64) -> bool {
    if value.len == 0 || value.len > max_len {
        return false;
    }
    for i in value.len {
        let c = value[i];
        if c >= 48 && c <= 57 { continue; }
        if c >= 65 && c <= 90 { continue; }
        if c >= 97 && c <= 122 { continue; }
        if c == 32 || c == 43 || c == 45 || c == 46 || c == 64 || c == 95 {
            continue;
        }
        return false;
    }
    return true;
}

fn parse_form_body(body: const u8[:], out: QueryParams&) -> QueryParseStatus {
    var target: u8[..MAX_HTTP_BODY_LEN + 1] = [];
    target.push(63);
    target.append(body);
    return parse_query(target, out);
}

fn find_user(id: i32) -> i64 {
    for i in users.len {
        if users[i].active && users[i].id == id {
            return i;
        }
    }
    return -1;
}

fn add_user(name: const u8[:], email: const u8[:]) -> i32 {
    var slot: i64 = -1;
    for i in users.len {
        if !users[i].active && slot < 0 {
            slot = i;
        }
    }
    if slot < 0 {
        if users.len >= MAX_USERS {
            return 0;
        }
        users.push(UserRecord {
            id: 0,
            name: "",
            email: "",
            active: true
        });
        slot = users.len - 1;
    }

    let id = next_user_id;
    next_user_id += 1;
    users[slot].id = id;
    users[slot].active = true;
    users[slot].name.clear();
    users[slot].name.append(name);
    users[slot].email.clear();
    users[slot].email.append(email);
    return id;
}

fn seed_users() {
    users.clear();
    next_user_id = 1;
    let first = add_user("Alice Smith", "alice@example.com");
    let second = add_user("Bob Jones", "bob@example.com");
    assert(first == 1);
    assert(second == 2);
}

fn write_error(res: feather::Response&, status: i32, message: const u8[:]) {
    res.status(status);
    var body: u8[..256] = [];
    body.append("{\"error\":\"");
    body.append(message);
    body.append("\"}");
    res.json(body);
}

fn append_user(out: u8[..MAX_HTTP_BODY_LEN]&, record: const UserRecord&) {
    out.append("{\"id\":");
    format(out, record.id);
    out.append(",\"name\":\"");
    out.append(record.name);
    out.append("\",\"email\":\"");
    out.append(record.email);
    out.append("\"}");
}

fn parse_user_id(text: const u8[:], out_id: i32&) -> bool {
    let parsed, ok = parse_int(text);
    if !ok || parsed < 1 || parsed > 2147483647 {
        return false;
    }
    out_id = parsed as i32;
    return true;
}

fn HomeHandler(req: feather::Request&, res: feather::Response&) {
    res.status(200);
    res.json("{\"service\":\"feather-rest-api\",\"users\":\"/users\"}");
}

fn ListUsersHandler(req: feather::Request&, res: feather::Response&) {
    var query: QueryParams = QueryParams { items: [] };
    let name = req.query("name", query);
    if name.status != QueryParseStatus.Ok {
        write_error(res, 400, "invalid query");
        return;
    }
    let filter = if name.found && name.has_value { name.value } else { "" };
    var body: u8[..MAX_HTTP_BODY_LEN] = [];
    body.push(91);
    var first = true;
    for i in users.len {
        if users[i].active && (filter.len == 0 || users[i].name == filter) {
            if !first {
                body.push(44);
            }
            first = false;
            append_user(body, users[i]);
        }
    }
    body.push(93);
    res.status(200);
    res.json(body);
}

fn GetUserHandler(req: feather::Request&, res: feather::Response&) {
    var id: i32 = 0;
    if !parse_user_id(req.param("id"), id) {
        write_error(res, 404, "user not found");
        return;
    }
    let index = find_user(id);
    if index < 0 {
        write_error(res, 404, "user not found");
        return;
    }
    var body: u8[..MAX_HTTP_BODY_LEN] = [];
    body.push(91);
    append_user(body, users[index]);
    body.push(93);
    res.status(200);
    res.json(body);
}

fn CreateUserHandler(req: feather::Request&, res: feather::Response&) {
    var form: QueryParams = QueryParams { items: [] };
    if parse_form_body(req.body(), form) != QueryParseStatus.Ok {
        write_error(res, 400, "invalid form body");
        return;
    }
    let name = get_query_param(form, "name");
    let email = get_query_param(form, "email");
    if !is_safe_text(name, 32) || !is_safe_text(email, 64) {
        write_error(res, 400, "invalid name or email");
        return;
    }
    let id = add_user(name, email);
    if id == 0 {
        write_error(res, 409, "user limit reached");
        return;
    }
    var location: u8[..32] = [];
    location.append("/users/");
    format(location, id);
    let index = find_user(id);
    var body: u8[..MAX_HTTP_BODY_LEN] = [];
    append_user(body, users[index]);
    res.status(201);
    res.header("Location", location);
    res.json(body);
}

fn UpdateUserHandler(req: feather::Request&, res: feather::Response&) {
    var id: i32 = 0;
    if !parse_user_id(req.param("id"), id) {
        write_error(res, 404, "user not found");
        return;
    }
    let index = find_user(id);
    if index < 0 {
        write_error(res, 404, "user not found");
        return;
    }
    var form: QueryParams = QueryParams { items: [] };
    if parse_form_body(req.body(), form) != QueryParseStatus.Ok {
        write_error(res, 400, "invalid form body");
        return;
    }
    let name = get_query_param(form, "name");
    let email = get_query_param(form, "email");
    if !is_safe_text(name, 32) || !is_safe_text(email, 64) {
        write_error(res, 400, "invalid name or email");
        return;
    }
    users[index].name.clear();
    users[index].name.append(name);
    users[index].email.clear();
    users[index].email.append(email);
    var body: u8[..MAX_HTTP_BODY_LEN] = [];
    append_user(body, users[index]);
    res.status(200);
    res.json(body);
}

fn DeleteUserHandler(req: feather::Request&, res: feather::Response&) {
    var id: i32 = 0;
    if !parse_user_id(req.param("id"), id) {
        write_error(res, 404, "user not found");
        return;
    }
    let index = find_user(id);
    if index < 0 {
        write_error(res, 404, "user not found");
        return;
    }
    users[index].active = false;
    res.status(204);
}

fn RequestLogMiddleware(
    phase: MiddlewarePhase,
    request: HttpRequest&,
    response: HttpResponse&
) -> MiddlewareAction {
    if phase == MiddlewarePhase.After {
        set_header(response, "X-Feather-Middleware", "rest-api");
    }
    return MiddlewareAction.Continue;
}

fn main() {
    var requested_port: i64 = 8080;
    if arg_count() > 1 {
        var port_text: u8[>..] = [];
        arg(1, port_text);
        let parsed, ok = parse_int(port_text);
        if !ok || parsed < 0 || parsed > 65535 {
            print("Usage: rest_api [port]");
            return;
        }
        requested_port = parsed;
    }

    seed_users();

    var config = default_server_config();
    config.port = requested_port as i32;

    let app = feather::create();
    app.get("/", HomeHandler);
    app.get("/users", ListUsersHandler);
    app.post("/users", CreateUserHandler);
    app.get("/users/:id", GetUserHandler);
    app.put("/users/:id", UpdateUserHandler);
    app.delete("/users/:id", DeleteUserHandler);
    app.use(RequestLogMiddleware);

    print("Feather REST API listening on http://", config.bind_address, ":", config.port);
    flush_stdout();

    var error: i64 = 0;
    app.listen_config(config, error);
    if error != 0 {
        print("Server failed: ", error, " - ", server_error_message(error));
    }
}
