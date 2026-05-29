const { ethers, artifacts } = require("hardhat");
const fs   = require("fs");
const path = require("path");

async function main() {
  const [admin, alice, bob, charlie] = await ethers.getSigners();
  console.log("\n🚀 Deploying LMSRFactory with admin:", admin.address);

  // ── 1. Deploy factory (also deploys MockToken internally) ──────────
  const Factory = await ethers.getContractFactory("LMSRFactory");
  const factory = await Factory.connect(admin).deploy();
  await factory.waitForDeployment();
  const factoryAddr = await factory.getAddress();
  const tokenAddr   = await factory.token();
  console.log("✅ LMSRFactory deployed:", factoryAddr);
  console.log("✅ MockToken deployed:  ", tokenAddr);

  // ── 2. Mint tokens to all test accounts ────────────────────────────
  const mint = ethers.parseEther("10000");
  for (const signer of [admin, alice, bob, charlie]) {
    const tx = await factory.connect(admin).mintTokens(signer.address, mint);
    await tx.wait();
  }
  console.log("✅ Minted 10,000 mUSDC to all 4 accounts");

  // ── 3. Create two starter markets ──────────────────────────────────
  const markets = [
    { question: "Will SpaceX reach Mars by 2028?",      liability: "500", fee: "0.02" },
    { question: "Will BTC hit $200k before end of 2025?", liability: "300", fee: "0.015" },
  ];

  for (const m of markets) {
    const tx = await factory.connect(admin).createMarket(
      m.question,
      ethers.parseEther(m.liability),
      ethers.parseEther(m.fee)
    );
    await tx.wait();
    console.log(`✅ Market created: "${m.question}"`);
  }

  // ── 4. Fetch ABIs ───────────────────────────────────────────────────
  const factoryArtifact = await artifacts.readArtifact("LMSRFactory");
  const marketArtifact  = await artifacts.readArtifact("LMSRMarket");
  const tokenArtifact   = await artifacts.readArtifact("MockToken");

  // ── 5. Write config.json ────────────────────────────────────────────
  const outDir = path.join(__dirname, "../frontend");
  if (!fs.existsSync(outDir)) fs.mkdirSync(outDir, { recursive: true });

  const config = {
    factoryAddress: factoryAddr,
    tokenAddress:   tokenAddr,
    factoryABI:     factoryArtifact.abi,
    marketABI:      marketArtifact.abi,
    tokenABI:       tokenArtifact.abi,
    accounts: {
      admin:   admin.address,
      alice:   alice.address,
      bob:     bob.address,
      charlie: charlie.address,
    }
  };

  fs.writeFileSync(
    path.join(outDir, "config.json"),
    JSON.stringify(config, null, 2)
  );

  console.log("\n✅ config.json written to frontend/");
  console.log("\n📋 Summary:");
  console.log("   Factory:", factoryAddr);
  console.log("   Token:  ", tokenAddr);
  console.log("   Admin:  ", admin.address);
  console.log("   Alice:  ", alice.address);
  console.log("   Bob:    ", bob.address);
  console.log("   Charlie:", charlie.address);
  console.log("\n🌐 Admin panel: http://localhost:3000/admin.html");
  console.log("🌐 Market lobby: http://localhost:3000\n");
}

main().catch(e => { console.error(e); process.exit(1); });
