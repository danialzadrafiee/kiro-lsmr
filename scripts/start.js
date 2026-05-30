/**
 * start.js — starts Hardhat node, deploys contracts, then serves frontend.
 * Usage: node scripts/start.js
 */
const { spawn, execSync } = require("child_process");
const path = require("path");

const ROOT = path.join(__dirname, "..");

function log(msg) {
  console.log("\x1b[36m" + msg + "\x1b[0m");
}

// ── 1. Start Hardhat node in background ──────────────────────
log("🔗 Starting Hardhat node...");
const node = spawn("npx", ["hardhat", "node"], {
  cwd: ROOT,
  stdio: ["ignore", "pipe", "pipe"],
  detached: false,
});

node.stderr.on("data", d => process.stderr.write(d));

// Wait until node is ready, then deploy
let ready = false;
node.stdout.on("data", (data) => {
  const text = data.toString();
  process.stdout.write(text);

  if (!ready && text.includes("Started HTTP and WebSocket JSON-RPC server")) {
    ready = true;
    deployAndServe();
  }
});

node.on("exit", (code) => {
  if (code !== null) {
    console.error("❌ Hardhat node exited with code", code);
    process.exit(1);
  }
});

// ── 2. Deploy then serve ──────────────────────────────────────
function deployAndServe() {
  log("\n🚀 Deploying contracts...");
  try {
    execSync("npx hardhat run scripts/deploy.js --network localhost", {
      cwd: ROOT,
      stdio: "inherit",
    });
  } catch (e) {
    console.error("❌ Deploy failed");
    node.kill();
    process.exit(1);
  }

  log("\n🌐 Starting frontend server...");
  require("./serve.js");
}

// ── Cleanup on exit ───────────────────────────────────────────
process.on("SIGINT",  () => { node.kill(); process.exit(0); });
process.on("SIGTERM", () => { node.kill(); process.exit(0); });
