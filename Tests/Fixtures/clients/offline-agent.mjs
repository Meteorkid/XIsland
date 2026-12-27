// 只在 XCTest 新建的临时目录运行官方 CLI。模型响应由本机固定返回，不调用在线模型。
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdir, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { basename, dirname, join } from "node:path";
import { once } from "node:events";
import { createInterface } from "node:readline";

const dir = process.env.X_ISLAND_TEST_RUNTIME_DIR;
assert.equal(process.env.X_ISLAND_TEST_MODE, "1");
assert.match(dir, /^\/tmp\/xi-(pi|qwen|gemini_cli|aider)-[\w-]+$/);
const agent = process.argv[3];
assert.ok(["pi", "qwen", "gemini_cli", "aider"].includes(agent));
assert.ok(dir.startsWith("/tmp/xi-" + agent + "-"));
assert.equal(process.env.HOME, dir);
const profile = join(dir, "Pi Profile");
if (agent === "pi") assert.equal(process.env.PI_CODING_AGENT_DIR, profile);
const cwd = join(dir, "workspace");
await mkdir(cwd);
const file = join(cwd, "fixture.txt");
await writeFile(file, "xisland-local-read-marker", {flag: "wx"});
let calls = 0;
const server = createServer(async (request, response) => {
  try {
    assert.equal(request.method, "POST");
    assert.equal(request.url, "/v1/chat/completions");
    assert.ok(++calls <= (agent === "pi" ? 2 : 6));
    let data = "";
    for await (const chunk of request) {
      data += chunk;
      assert.ok(data.length < 2_000_000);
    }
    const payload = JSON.parse(data);
    if (agent === "aider") {
      assert.equal(calls, 1);
      assert.match(JSON.stringify(payload.messages), /AIDER_FIXTURE/);
      response.writeHead(200, {"content-type":"application/json"});
      response.end(JSON.stringify({id:"chatcmpl-fixture", object:"chat.completion", created:1, model:"fixture",
        choices:[{index:0, message:{role:"assistant", content:"Local test complete."}, finish_reason:"stop"}],
        usage:{prompt_tokens:12,completion_tokens:4,total_tokens:16}}));
      return;
    }
    const results = payload.messages.filter(line => line.role === "tool");
    // Qwen 在输出正文后还可能请求标题等辅助文本。只回复固定文本，不再发起任何工具。
    if (calls > 2) {
      console.log("Auxiliary local completion", calls, "stream", !!payload.stream, "tools", payload.tools?.length ?? 0);
      if (!payload.stream) {
        response.writeHead(200, {"content-type":"application/json"});
        response.end(JSON.stringify({id:"chatcmpl-metadata", object:"chat.completion", created:1,
          model:"fixture", choices:[{index:0, message:{role:"assistant", content:"Fixture"}, finish_reason:"stop"}]}));
        return;
      }
    }
    if (calls <= 2) assert.equal(results.length, calls - 1);
    if (calls === 2) assert.match(JSON.stringify(results), /xisland-local-read-marker/);
    response.writeHead(200, {"content-type": "text/event-stream"});
    function send(delta, finish_reason = null) {
      const chunk = {id:"chatcmpl-local", object:"chat.completion.chunk", created:1,
        model:"fixture", choices:[{index:0, delta, finish_reason}]};
      response.write("data: " + JSON.stringify(chunk) + "\n\n");
    }
    send({role:"assistant"});
    if (calls === 1) {
      const name = agent === "pi" ? "read" : "read_file";
      const tool = payload.tools.find(item => item.function?.name === name)?.function;
      const key = ["path", "file_path", "absolute_path"].find(k => tool?.parameters?.properties?.[k]);
      assert.ok(key, "Missing native read tool");
      send({tool_calls:[{index:0, id:"call-" + agent + "-read", type:"function",
        function:{name, arguments:JSON.stringify({[key]:file})}}]});
      send({}, "tool_calls");
    } else {
      send({content:"Local test complete."});
      send({}, "stop");
    }
    response.end("data: [DONE]\n\n");
  } catch (error) {
    console.error("Local fixture rejected request", calls, error.name, error.code);
    process.exitCode = 1;
    response.writeHead(500);
    response.end("Unexpected fixture request");
  }
});
server.listen(0, "127.0.0.1");
await once(server, "listening");
try {
  const endpoint = "http://127.0.0.1:" + server.address().port + "/v1";
  const prompt = "Read fixture.txt once and confirm completion.";
  let args;
  const rpc = agent === "pi" && process.env.X_ISLAND_TEST_PI_RPC === "1";
  if (agent === "pi") {
    const model = {id:"fixture", name:"Local fixture", reasoning:false, input:["text"],
      contextWindow:128000, maxTokens:1024, cost:{input:0, output:0, cacheRead:0, cacheWrite:0}};
    await writeFile(join(profile, "models.json"), JSON.stringify({providers:{"xisland-local":{
      api:"openai-completions", baseUrl:endpoint, apiKey:"offline-fixture", models:[model]
    }}}), {flag:"wx"});
    await writeFile(join(profile, "settings.json"), JSON.stringify({retry:{enabled:false},
      compaction:{enabled:false}}), {flag:"wx"});
    args = ["--offline", "--no-mcp", "--no-context-files", "--no-skills", "--no-prompt-templates",
      "--no-themes", "--no-approve", "--no-session", "--tools", "read", "--print", "--mode", "json",
      "--provider", "xisland-local", "--model", "fixture", "--thinking", "off", prompt];
    if (rpc) {
      // 旧版 Pi 的打印模式会在异步插件事件队列完成前退出。由真实 RPC 宿主按序关闭会话。
      await writeFile(join(profile, "extensions", "fixture-close.ts"),
        'export default function(pi){ pi.on("agent_end", async (_,ctx)=>{ctx.shutdown()}); }',
        {flag:"wx",mode:0o600});
      args = ["--no-session","--no-skills","--no-prompt-templates","--tools","read",
        "--mode","rpc","--provider","xisland-local","--model","fixture","--thinking","off"];
    }
  } else if (agent === "gemini_cli") {
    // Gemini CLI 自带的回放格式。模型回复为夹具，文件读取和 hooks 仍由官方客户端执行。
    const responses = join(dir, "model.responses");
    const stream = part => JSON.stringify({
      method:"generateContentStream", response:[
        {candidates:[{content:{parts:[part], role:"model"},index:0}]},
        {candidates:[{content:{parts:[],role:"model"},finishReason:"STOP",index:0}]}
      ]
    });
    await writeFile(responses, [
      stream({functionCall:{name:"read_file", args:{file_path:"fixture.txt"}}}),
      stream({text:"Local test complete."})
    ].join("\n") + "\n", {flag:"wx"});
    args = ["--fake-responses", responses, "--output-format", "json", "-p", prompt];
    process.env.GOOGLE_GEMINI_BASE_URL = endpoint;
    process.env.GEMINI_API_KEY = "offline-fixture";
    process.env.GEMINI_CLI_NO_RELAUNCH = "1";
  } else if (agent === "aider") {
    assert.equal(basename(process.argv[2]), "aider");
    process.env.PATH = dirname(process.argv[2]) + ":/usr/bin:/bin";
    process.env.LITELLM_LOCAL_MODEL_COST_MAP = "True";
    process.env.OPENAI_API_BASE = endpoint;
    process.env.OPENAI_API_KEY = "offline-fixture";
    args = ["aider", "--model", "openai/fixture", "--openai-api-base", endpoint, "--chat-mode", "ask",
      "--no-analytics", "--no-check-update", "--no-git", "--no-fancy-input", "--no-pretty", "--no-stream",
      "--no-show-model-warnings", "--no-auto-commits"];
  } else {
    args = ["--auth-type", "openai", "--openai-base-url", endpoint, "--openai-api-key", "offline-fixture",
      "--model", "fixture", "--telemetry=false", "--core-tools=read_file", "--max-tool-calls", "1",
      "--output-format", "json", "-p", prompt];
  }
  const executable = agent === "aider" ? join(dir,"di-bridge") : process.execPath;
  const child = spawn(executable, agent === "aider" ? args : [process.argv[2], ...args],
    {cwd, stdio:[agent === "aider" || rpc ? "pipe" : "ignore", "pipe", "pipe"], timeout:20000, killSignal:"SIGTERM"});
  if (agent === "aider") child.stdin.end("Reply to AIDER_FIXTURE.\n/exit\n");
  let stdout = "", stderr = "";
  child.stderr.on("data", buf => { stderr += buf; });
  child.stdout.on("data", buf => { stdout += buf; });
  if (rpc) {
    const lines = createInterface({input:child.stdout});
    lines.on("line", line => {
      const item = JSON.parse(line);
      if (item.type === "agent_end") child.stdin.write('{"id":"finish","type":"get_state"}\n');
    });
    child.stdin.write(JSON.stringify({id:"read",type:"prompt",message:prompt})+"\n");
  }
  const [code] = await once(child, "close");
  if (code || (agent !== "gemini_cli" && !calls)) console.error("Unexpected CLI exit", code, calls, stderr.slice(-640));
  assert.equal(code, 0, "CLI initialization or execution failed");
  if (agent !== "aider") assert.doesNotMatch(stderr, /\[XIsland\]/);
  if (agent === "gemini_cli") assert.equal(calls, 0);
  else if (agent === "aider") assert.equal(calls, 1);
  else assert.ok(calls >= 2);
  assert.match(stdout, /Local test complete\./);
  console.log(agent, "completed the offline CLI scenario.");
} finally {
  server.close();
  server.closeAllConnections();
}
