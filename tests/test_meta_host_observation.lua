-- Проверяем обёртку circular с событиями SNI без nfqws2.
local output = assert(os.getenv("Z2K_META_HOSTS_FILE"))
local pending
function timer_set(name, callback, milliseconds, oneshot)
  assert(name and milliseconds > 0 and oneshot and not pending)
  pending = callback
end

function getpid() return 1 end

function circular() return 7 end
dofile("files/lua/z2k-state-persist.lua")

local function observe(host, payload, outgoing, hostname_is_ip)
  assert(circular(nil, {
    outgoing = outgoing ~= false,
    l7payload = payload or "tls_client_hello",
    track = { hostname = host, hostname_is_ip = hostname_is_ip },
  }) == 7, "наблюдение изменило результат circular")
end

local function read_output()
  local f = io.open(output, "r")
  if not f then return nil end
  local content = f:read("*a")
  f:close()
  return content
end

local function publish()
  local callback = assert(pending, "новые имена Meta не поставлены в очередь записи")
  pending = nil
  callback()
end

for _, hostname in ipairs({
  "i.instagram.com",
  "scontent.cdninstagram.com",
  "video-a.badfbcdn.net",
  "video-a.fbcdn.net.example",
  "uuid-netseer-ipaddr-assoc.xz.fbcdn.net",
  "video-netseer-ipaddr-assoc.xz.fbcdn.net",
  "random.cdninstagram.com",
  "video-a..fbcdn.net",
  "video-a.fbcdn.net.",
  "video-.fbcdn.net",
  "video-a.-edge.fbcdn.net",
  "video_a.fbcdn.net",
  "video-a.fbcdn.net\nvideo-injected.fbcdn.net",
  "video-" .. string.rep("x", 58) .. ".fbcdn.net",
  "video-" .. string.rep("x", 57) .. "." .. string.rep("a", 63) .. "."
    .. string.rep("b", 63) .. "." .. string.rep("c", 52) .. ".fbcdn.net",
}) do
  observe(hostname)
end
observe("video-direction.fbcdn.net", "tls_client_hello", false)
observe("video-marked-as-ip.fbcdn.net", "tls_client_hello", true, true)
observe("video-irrelevant-payload.fbcdn.net", "tls_server_hello")
assert(not pending and not read_output(), "посторонний или некорректный ввод поставлен в очередь")

observe("SCONTENT-ONE.CDNINSTAGRAM.COM")
observe("video-two.edge.fbcdn.net", "quic_initial")
observe("scontent-three.whatsapp.net")
observe("SContent-one.CdnInstagram.Com")
assert(not read_output(), "запись появилась до таймера")
publish()
assert(read_output() == "video-two.edge.fbcdn.net\nscontent-one.cdninstagram.com\n")

observe("video-two.edge.fbcdn.net", "quic_initial")
assert(not pending, "повтор наблюдаемого имени вызвал запись")

local long_name = "video-" .. string.rep("x", 57) .. "." .. string.rep("a", 63) .. "."
  .. string.rep("b", 63) .. "." .. string.rep("c", 51) .. ".fbcdn.net"
assert(#long_name == 253)
observe("graph-fallback.instagram.com")
observe("test-gateway.instagram.com")
observe("i-fallback.instagram.com")
observe("img.video-a.fbcdn.net")
observe("api-edge.whatsapp.com", "quic_initial")
observe("instagram.c10r.instagram.com")
observe("video-test.instagram.com")
assert(not pending, "служебное имя попало в окно медиа")
observe(long_name)
observe("static-three.fbcdn.net")
observe("scontent-four.cdninstagram.com")
publish()
local expected = {"scontent-four.cdninstagram.com", "static-three.fbcdn.net",
                  long_name, "video-two.edge.fbcdn.net"}
assert(read_output() == table.concat(expected, "\n") .. "\n", "лимит окна не соблюдён")
observe("scontent-one.cdninstagram.com")
publish()
assert(read_output():match("^scontent%-one%.cdninstagram%.com\n"), "вытесненное имя не вернулось")
print("[PASS] Окно SNI содержит до четырёх медиаимён Meta")
