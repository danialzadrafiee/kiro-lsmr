const { ethers } = require("hardhat");
const fs = require("fs");
const path = require("path");

async function main() {
  const [admin, alice, bob, charlie] = await ethers.getSigners();
  console.log("\n🚀 Deploying with admin:", admin.address);

  // ── 1. Deploy MockToken ──────────────────────────────────────────
  const Token = await ethers.getContractFactory("MockToken");
  const token = await Token.deploy();
  await token.waitForDeployment();
  console.log("✅ MockToken deployed:", await token.getAddress());

  // ── 2. Mint tokens for all accounts ─────────────────────────────
  const mint = ethers.parseEther("10000");
  for (const signer of [admin, alice, bob, charlie]) {
    await token.connect(signer).mint(mint);
  }
  console.log("✅ Minted 10,000 tokens to all 4 accounts");

  // ── 3. Deploy LMSRMarket ─────────────────────────────────────────
  const liability = ethers.parseEther("500");   // $500 max risk
  const feeRate   = ethers.parseEther("0.02");  // 2% fee
  const question  = "Will SpaceX reach Mars by 2028?";

  // Pre-compute the market address BEFORE sending the approve tx.
  // The approve tx will consume nonce N, so the deploy tx uses nonce N+1.
  const Market = await ethers.getContractFactory("LMSRMarket");
  const currentNonce = await ethers.provider.getTransactionCount(admin.address);
  const marketAddr = ethers.getCreateAddress({
    from: admin.address,
    nonce: currentNonce + 1   // deploy tx is one nonce after the approve tx
  });
  await token.connect(admin).approve(marketAddr, liability);

  const market = await Market.connect(admin).deploy(
    await token.getAddress(),
    liability,
    feeRate,
    question
  );
  await market.waitForDeployment();
  console.log("✅ LMSRMarket deployed:", await market.getAddress());

  // ── 4. Save addresses + ABI to frontend/ ────────────────────────
  const outDir = path.join(__dirname, "../frontend");
  if (!fs.existsSync(outDir)) fs.mkdirSync(outDir, { recursive: true });

  // Get ABIs from artifacts
  const tokenArtifact  = await artifacts.readArtifact("MockToken");
  const marketArtifact = await artifacts.readArtifact("LMSRMarket");

  const config = {
    tokenAddress:  await token.getAddress(),
    marketAddress: await market.getAddress(),
    tokenABI:      tokenArtifact.abi,
    marketABI:     marketArtifact.abi,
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
  console.log("   Token:   ", config.tokenAddress);
  console.log("   Market:  ", config.marketAddress);
  console.log("   Admin:   ", admin.address);
  console.log("   Alice:   ", alice.address);
  console.log("   Bob:     ", bob.address);
  console.log("   Charlie: ", charlie.address);
  console.log("\n🌐 Open frontend/index.html in your browser to start trading!\n");
}

main().catch((e) => { console.error(e); process.exit(1); });
