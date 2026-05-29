/**
 * Minimal static file server for the frontend folder.
 * Also serves /artifacts/* from the project root artifacts folder.
 * No extra dependencies — uses only Node.js built-ins.
 * Run: node scripts/serve.js
 */
const http = require("http");
const fs   = require("fs");
const path = require("path");

const PORT       = 3000;
const ROOTDIR    = path.join(__dirname, "../frontend");
const ARTIFACTSDIR = path.join(__dirname, "../artifacts");

const MIME = {
  ".html": "text/html",
  ".js":   "application/javascript",
  ".json": "application/json",
  ".css":  "text/css",
};

const server = http.createServer((req, res) => {
  let filePath;

  // Serve /artifacts/* from the project artifacts directory
  if (req.url.startsWith("/artifacts/")) {
    filePath = path.join(ARTIFACTSDIR, req.url.slice("/artifacts/".length));
  } else {
    filePath = path.join(ROOTDIR, req.url === "/" ? "/index.html" : req.url);
  }

  const ext = path.extname(filePath);

  fs.readFile(filePath, (err, data) => {
    if (err) {
      res.writeHead(404); res.end("Not found");
      return;
    }
    res.writeHead(200, {
      "Content-Type": MIME[ext] || "text/plain",
      // Allow cross-origin requests from the same host (for ethers.js)
      "Access-Control-Allow-Origin": "*"
    });
    res.end(data);
  });
});

server.listen(PORT, () => {
  console.log(`\n🌐 Frontend running at http://localhost:${PORT}\n`);
});
