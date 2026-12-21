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

enum RestHandler {
    Home,
    ListUsers,
    GetUser,
    CreateUser,
    UpdateUser,
    DeleteUser
}

enum RestMiddleware {
    RequestLog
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

fn write_error(response: HttpResponse&, status: i32, message: const u8[:]) {
    response.status = status;
    set_header(response, "Content-Type", "application/json");
    set_body(response, "{\"error\":\"");
    response.body.append(message);
    response.body.append("\"}");
}

fn append_user(response: HttpResponse&, record: const UserRecord&) {
    response.body.append("{\"id\":");
    format(response.body, record.id);
    response.body.append(",\"name\":\"");
    response.body.append(record.name);
    response.body.append("\",\"email\":\"");
    response.body.append(record.email);
    response.body.append("\"}");
}

fn parse_user_id(params: const RouteParams&, out_id: i32&) -> bool {
    let parsed, ok = parse_int(get_route_param(params, "id"));
    if !ok || parsed < 1 || parsed > 2147483647 {
        return false;
    }
    out_id = parsed as i32;
    return true;
}

fn rest_handler(
    handler:  RestHandler,
    request:  HttpRequest&,
    params:   const RouteParams&,
    response: HttpResponse&
) -> HandlerResult {
    if handler == RestHandler.Home {
        set_header(response, "Content-Type", "application/json");
        set_body(response, "{\"service\":\"feather-rest-api\",\"users\":\"/users\"}");
        return HandlerResult.Ok;
    }

    if handler == RestHandler.ListUsers {
        var query: QueryParams = QueryParams { items: [] };
        if parse_query(request.target, query) != QueryParseStatus.Ok {
            write_error(response, 400, "invalid query");
            return HandlerResult.Ok;
        }
        let filter = get_query_param(query, "name");
        set_header(response, "Content-Type", "application/json");
        set_body(response, "[");
        var first = true;
        for i in users.len {
            if users[i].active && (filter.len == 0 || users[i].name == filter) {
                if !first {
                    response.body.append(",");
                }
                first = false;
                append_user(response, users[i]);
            }
        }
        response.body.append("]");
        return HandlerResult.Ok;
    }

    if handler == RestHandler.GetUser {
        var id: i32 = 0;
        if !parse_user_id(params, id) {
            write_error(response, 404, "user not found");
            return HandlerResult.Ok;
        }
        let index = find_user(id);
        if index < 0 {
            write_error(response, 404, "user not found");
            return HandlerResult.Ok;
        }
        set_header(response, "Content-Type", "application/json");
        set_body(response, "[");
        append_user(response, users[index]);
        response.body.append("]");
        return HandlerResult.Ok;
    }

    if handler == RestHandler.CreateUser {
        var form: QueryParams = QueryParams { items: [] };
        if parse_form_body(request.body, form) != QueryParseStatus.Ok {
            write_error(response, 400, "invalid form body");
            return HandlerResult.Ok;
        }
        let name = get_query_param(form, "name");
        let email = get_query_param(form, "email");
        if !is_safe_text(name, 32) || !is_safe_text(email, 64) {
            write_error(response, 400, "invalid name or email");
            return HandlerResult.Ok;
        }
        let id = add_user(name, email);
        if id == 0 {
            write_error(response, 409, "user limit reached");
            return HandlerResult.Ok;
        }
        response.status = 201;
        set_header(response, "Content-Type", "application/json");
        var location: u8[..32] = [];
        location.append("/users/");
        format(location, id);
        set_header(response, "Location", location);
        let index = find_user(id);
        set_body(response, "");
        append_user(response, users[index]);
        return HandlerResult.Ok;
    }

    if handler == RestHandler.UpdateUser {
        var id: i32 = 0;
        if !parse_user_id(params, id) {
            write_error(response, 404, "user not found");
            return HandlerResult.Ok;
        }
        let index = find_user(id);
        if index < 0 {
            write_error(response, 404, "user not found");
            return HandlerResult.Ok;
        }
        var form: QueryParams = QueryParams { items: [] };
        if parse_form_body(request.body, form) != QueryParseStatus.Ok {
            write_error(response, 400, "invalid form body");
            return HandlerResult.Ok;
        }
        let name = get_query_param(form, "name");
        let email = get_query_param(form, "email");
        if !is_safe_text(name, 32) || !is_safe_text(email, 64) {
            write_error(response, 400, "invalid name or email");
            return HandlerResult.Ok;
        }
        users[index].name.clear();
        users[index].name.append(name);
        users[index].email.clear();
        users[index].email.append(email);
        set_header(response, "Content-Type", "application/json");
        set_body(response, "");
        append_user(response, users[index]);
        return HandlerResult.Ok;
    }

    if handler == RestHandler.DeleteUser {
        var id: i32 = 0;
        if !parse_user_id(params, id) {
            write_error(response, 404, "user not found");
            return HandlerResult.Ok;
        }
        let index = find_user(id);
        if index < 0 {
            write_error(response, 404, "user not found");
            return HandlerResult.Ok;
        }
        users[index].active = false;
        response.status = 204;
        return HandlerResult.Ok;
    }

    return HandlerResult.Ok;
}

fn rest_middleware(
    middleware: RestMiddleware,
    phase:      MiddlewarePhase,
    request:    HttpRequest&,
    response:   HttpResponse&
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

    var app: Router<RestHandler, RestMiddleware> = new_router<RestHandler, RestMiddleware>();
    assert(app.get("/", RestHandler.Home) == RouterError.Ok);
    assert(app.get("/users", RestHandler.ListUsers) == RouterError.Ok);
    assert(app.post("/users", RestHandler.CreateUser) == RouterError.Ok);
    assert(app.get("/users/:id", RestHandler.GetUser) == RouterError.Ok);
    assert(app.put("/users/:id", RestHandler.UpdateUser) == RouterError.Ok);
    assert(app.delete("/users/:id", RestHandler.DeleteUser) == RouterError.Ok);
    assert(app.use(RestMiddleware.RequestLog) == RouterError.Ok);

    var config = default_server_config();
    config.port = requested_port as i32;

    print("Feather REST API listening on http://", config.bind_address, ":", config.port);
    flush_stdout();

    var error: i64 = 0;
    if !app.listen_config(config, error, rest_handler, rest_middleware) {
        print("Server failed: ", error);
    }
}
