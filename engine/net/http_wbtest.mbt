///|
fn bs(s : String) -> Bytes {
  @utf8.encode(s)
}

///|
test "parse_url basic/port/query/reject" {
  let u = parse_url("http://127.0.0.1:8080/a/b?x=1").unwrap()
  assert_eq(u.host, "127.0.0.1")
  assert_eq(u.port, 8080)
  assert_eq(u.path, "/a/b?x=1")
  let d = parse_url("http://Example.COM").unwrap()
  assert_eq(d.host, "example.com")
  assert_eq(d.port, 80)
  assert_eq(d.path, "/")
  let q = parse_url("http://h?k=v").unwrap()
  assert_eq(q.path, "/?k=v")
  let s = parse_url("https://Example.com/x").unwrap()
  assert_eq(s.host, "example.com")
  assert_eq(s.port, 443)
  assert_eq(s.path, "/x")
  assert_eq(parse_url("https://h:8443/").unwrap().port, 8443)
  assert_true(parse_url("ftp://h/") is None)
  assert_true(parse_url("http://") is None)
  assert_true(parse_url("http://h:abc/") is None)
  assert_true(parse_url("http://h:99999/") is None)
}

///|
test "build_request GET/POST" {
  let u = Url::{ host: "127.0.0.1", port: 8080, path: "/x?y=1" }
  let g = build_request("GET", u, "")
  assert_true(g.starts_with("GET /x?y=1 HTTP/1.1\r\nHost: 127.0.0.1:8080\r\n"))
  assert_true(g.contains("Connection: close\r\n"))
  assert_true(g.ends_with("\r\n\r\n"))
  let p = build_request("POST", u, "a=1&b=2")
  assert_true(p.starts_with("POST /x?y=1 HTTP/1.1\r\n"))
  assert_true(p.contains("Content-Length: 7\r\n"))
  assert_true(p.ends_with("\r\n\r\na=1&b=2"))
}

///|
test "parse_response content-length/headers/body" {
  let raw = bs("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\nX-Test: a\r\n\r\nhelloEXTRA")
  let r = parse_response(raw).unwrap()
  assert_eq(r.status, 200)
  assert_eq(header(r, "content-type"), Some("text/html"))
  assert_eq(header(r, "x-test"), Some("a"))
  assert_eq(body_text(r), "hello")
}

///|
test "parse_response no content-length reads to EOF; 404; invalid" {
  let r = parse_response(bs("HTTP/1.0 404 Not Found\r\nServer: x\r\n\r\nmissing")).unwrap()
  assert_eq(r.status, 404)
  assert_eq(body_text(r), "missing")
  assert_true(parse_response(bs("garbage")) is None)
  assert_true(parse_response(bs("HTTP/1.1 200 OK\r\nContent-Length: 99\r\n\r\nshort")) is None)
}

///|
test "parse_response chunked with extension and CL ignored" {
  let raw = bs("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 999\r\n\r\n3;ext=1\r\nA0B\r\n2\r\nXY\r\n0\r\n\r\n")
  let r = parse_response(raw).unwrap()
  assert_eq(r.body.length(), 5)
  assert_eq(body_text(r), "A0BXY")
}

///|
test "build_request uppercase + GET/HEAD no body" {
  let u = Url::{ host: "h", port: 80, path: "/p" }
  let p = build_request("post", u, "a=1")
  assert_true(p.starts_with("POST /p HTTP/1.1\r\nHost: h\r\n"))
  assert_true(p.contains("Content-Length: 3\r\n"))
  assert_true(p.ends_with("\r\n\r\na=1"))
  let g = build_request("GET", u, "ignored")
  assert_true(g.ends_with("\r\n\r\n"))
  assert_false(g.contains("Content-Length"))
  assert_false(g.contains("ignored"))
  let h = build_request("HEAD", u, "x")
  assert_false(h.contains("Content-Length"))
}

///|
test "parse_url fragment/port overflow/rejects" {
  let u = parse_url("http://h:80/a#frag").unwrap()
  assert_eq(u.host, "h")
  assert_eq(u.port, 80)
  assert_eq(u.path, "/a")
  let f = parse_url("http://h#frag").unwrap()
  assert_eq(f.host, "h")
  assert_eq(f.path, "/")
  assert_true(parse_url("http://h:4294967376/") is None)
  assert_true(parse_url("http://h:0/") is None)
  assert_true(parse_url("http://h:/") is None)
  assert_true(parse_url("http://user@h/") is None)
}

///|
test "parse_response strict status line" {
  assert_true(parse_response(bs("HTTP/2 200 OK\r\nContent-Length: 0\r\n\r\n")) is None)
  assert_true(parse_response(bs("HTTP/1.1 20 OK\r\nContent-Length: 0\r\n\r\n")) is None)
  assert_true(parse_response(bs("HTTP/1.1 2000 OK\r\nContent-Length: 0\r\n\r\n")) is None)
  assert_true(parse_response(bs("HTTP/1.1 000 X\r\nContent-Length: 0\r\n\r\n")) is None)
  assert_true(parse_response(bs("HTTP/1.1 600 X\r\nContent-Length: 0\r\n\r\n")) is None)
  assert_true(parse_response(bs("HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n")) is Some(_))
  assert_eq(parse_response(bs("HTTP/1.0 200 OK\r\n\r\n")).unwrap().status, 200)
}

///|
test "build_request_with_headers + CRLF injection skipped" {
  let u = Url::{ host: "h", port: 80, path: "/p" }
  let r = build_request_with_headers("GET", u, "", [("X-Test", "abc"), ("Bad", "a\r\nInjected: 1")])
  assert_true(r.contains("X-Test: abc\r\n"))
  assert_false(r.contains("Injected"))
  assert_true(r.contains("Connection: close\r\n"))
}

///|
test "keep-alive flags + response_has_length + build_request_conn" {
  let r = parse_response(bs("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi")).unwrap()
  assert_true(r.keep_alive)
  let c = parse_response(bs("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 0\r\n\r\n")).unwrap()
  assert_false(c.keep_alive)
  let h10 = parse_response(bs("HTTP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n")).unwrap()
  assert_false(h10.keep_alive)
  assert_true(response_has_length(bs("HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\n")))
  assert_true(response_has_length(bs("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n")))
  assert_false(response_has_length(bs("HTTP/1.0 200 OK\r\n\r\n")))
  let u = Url::{ host: "h", port: 80, path: "/p" }
  assert_true(build_request_conn("GET", u, "", [], true).contains("Connection: keep-alive\r\n"))
  assert_true(build_request("GET", u, "").contains("Connection: close\r\n"))
}

///|
test "parse_url IPv6 literal + Host header brackets" {
  let u = parse_url("http://[::1]:18081/get").unwrap()
  assert_eq(u.host, "::1")
  assert_eq(u.port, 18081)
  assert_eq(u.path, "/get")
  let d = parse_url("https://[2001:db8::1]/x").unwrap()
  assert_eq(d.host, "2001:db8::1")
  assert_eq(d.port, 443)
  assert_true(parse_url("http://[::1") is None)
  assert_true(parse_url("http://::1:80/") is None)
  let req = build_request("GET", u, "")
  assert_true(req.contains("Host: [::1]:18081\r\n"))
}
