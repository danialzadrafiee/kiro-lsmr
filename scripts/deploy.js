const { ethers, artifacts } = require("hardhat");
const fs   = require("fs");
const path = require("path");

async function main() {
  const [admin, alice, bob, charlie] = await ethers.getSigners();
  console.log("\n🚀 Deploying with admin:", admin.address);

  // ── 1. Deploy LMSRFactory ────────────────────────────────────────
  // Factory constructor also deploys MockToken internally.
  const Factory = await ethers.getContractFactory("LMSRFactory");
  const factory = await Factory.connect(admin).deploy();
  await factory.waitForDeployment();
  const factoryAddr = await factory.getAddress();
  console.log("✅ LMSRFactory deployed:", factoryAddr);

  // ── 2. Get the token address from factory ────────────────────────
  const tokenAddr = await factory.token();
  console.log("✅ tUSDC.e (via factory):", tokenAddr);

  // ── 3. Mint test tokens to all accounts ─────────────────────────
  const mintAmt = ethers.parseEther("10000");
  for (const signer of [admin, alice, bob, charlie]) {
    await factory.mintTokens(signer.address, mintAmt);
  }
  console.log("✅ Minted 10,000 TUSDCE to all 4 accounts");

  // ── 4. Create a sample market ────────────────────────────────────
  const liability = ethers.parseEther("500");   // 500 TUSDCE max risk
  const feeRate   = ethers.parseEther("0.02");  // 2% fee
  const question  = "Will SpaceX reach Mars by 2028?";

  const tx = await factory.connect(admin).createMarket(question, liability, feeRate);
  const receipt = await tx.wait();

  // Parse MarketCreated event to get market address
  const factoryArtifact = await artifacts.readArtifact("LMSRFactory");
  const iface = new ethers.Interface(factoryArtifact.abi);
  let marketAddr;
  for (const log of receipt.logs) {
    try {
      const parsed = iface.parseLog(log);
      if (parsed.name === "MarketCreated") {
        marketAddr = parsed.args.market;
        break;
      }
    } catch {}
  }
  console.log("✅ Sample market created:", marketAddr);

  // ── 5. Save config to frontend/ ──────────────────────────────────
  const outDir = path.join(__dirname, "../frontend");
  if (!fs.existsSync(outDir)) fs.mkdirSync(outDir, { recursive: true });

  const tokenArtifact   = await artifacts.readArtifact("MockToken");
  const marketArtifact  = await artifacts.readArtifact("LMSRMarket");
  const factoryArtifact2 = await artifacts.readArtifact("LMSRFactory");

  const config = {
    factoryAddress: factoryAddr,
    tokenAddress:   tokenAddr,
    tokenDecimals:  18,
    tokenSymbol:    "TUSDCE",
    tokenABI:       tokenArtifact.abi,
    marketABI:      marketArtifact.abi,
    factoryABI:     factoryArtifact2.abi,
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
  console.log("   Factory: ", factoryAddr);
  console.log("   Token:   ", tokenAddr);
  console.log("   Market:  ", marketAddr);
  console.log("   Admin:   ", admin.address);
  console.log("   Alice:   ", alice.address);
  console.log("   Bob:     ", bob.address);
  console.log("   Charlie: ", charlie.address);
  console.log("\n🌐 Run: npm run serve  →  open http://localhost:3000\n");
}

main().catch((e) => { console.error(e); process.exit(1); });
