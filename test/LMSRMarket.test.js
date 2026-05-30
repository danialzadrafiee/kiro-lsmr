const { expect } = require("chai");
const { ethers } = require("hardhat");

describe("LMSR Prediction Market", function () {
  let factory, token, market;
  let admin, alice, bob;

  const LIABILITY = ethers.parseEther("500");   // 500 tokens
  const FEE_RATE  = ethers.parseEther("0.02");  // 2%
  const QUESTION  = "Will ETH hit $10k in 2025?";

  // ─── Setup ────────────────────────────────────────────────────────────────
  beforeEach(async function () {
    [admin, alice, bob] = await ethers.getSigners();

    const Factory = await ethers.getContractFactory("LMSRFactory");
    factory = await Factory.deploy();
    await factory.waitForDeployment();

    token = await ethers.getContractAt("MockToken", await factory.token());

    // Create a market
    const tx = await factory.createMarket(QUESTION, LIABILITY, FEE_RATE);
    const receipt = await tx.wait();
    const event = receipt.logs
      .map(l => { try { return factory.interface.parseLog(l); } catch { return null; } })
      .find(e => e && e.name === "MarketCreated");

    market = await ethers.getContractAt("LMSRMarket", event.args.market);

    // Give alice and bob tokens
    await factory.mintTokens(alice.address, ethers.parseEther("1000"));
    await factory.mintTokens(bob.address,   ethers.parseEther("1000"));

    // Approve market to spend their tokens
    await token.connect(alice).approve(await market.getAddress(), ethers.MaxUint256);
    await token.connect(bob).approve(await market.getAddress(),   ethers.MaxUint256);
  });

  // ─── MockToken ────────────────────────────────────────────────────────────
  describe("MockToken", function () {
    it("has correct name and symbol", async function () {
      expect(await token.name()).to.equal("TUSDCE");
      expect(await token.symbol()).to.equal("TUSDCE");
      expect(await token.decimals()).to.equal(18);
    });

    it("mints tokens to users", async function () {
      expect(await token.balanceOf(alice.address)).to.equal(ethers.parseEther("1000"));
    });

    it("allows transfer", async function () {
      await token.connect(alice).transfer(bob.address, ethers.parseEther("100"));
      expect(await token.balanceOf(bob.address)).to.equal(ethers.parseEther("1100"));
    });

    it("owner can close minting", async function () {
      await token.connect(admin).setMintOpen(false);
      await expect(
        token.connect(alice).mint(ethers.parseEther("1"))
      ).to.be.revertedWith("minting closed");
    });

    it("burn reduces balance and totalSupply", async function () {
      const before = await token.totalSupply();
      await token.connect(alice).burn(ethers.parseEther("100"));
      expect(await token.balanceOf(alice.address)).to.equal(ethers.parseEther("900"));
      expect(await token.totalSupply()).to.equal(before - ethers.parseEther("100"));
    });
  });

  // ─── Factory ──────────────────────────────────────────────────────────────
  describe("LMSRFactory", function () {
    it("deploys with correct admin", async function () {
      expect(await factory.admin()).to.equal(admin.address);
    });

    it("tracks market count", async function () {
      expect(await factory.marketCount()).to.equal(1n);
    });

    it("stores market info correctly", async function () {
      const info = await factory.getMarket(0);
      expect(info.question).to.equal(QUESTION);
      expect(info.liability).to.equal(LIABILITY);
      expect(info.feeRate).to.equal(FEE_RATE);
    });

    it("can create multiple markets", async function () {
      await factory.createMarket("Will BTC hit $200k?", ethers.parseEther("100"), FEE_RATE);
      expect(await factory.marketCount()).to.equal(2n);
    });

    it("reverts on empty question", async function () {
      await expect(
        factory.createMarket("", LIABILITY, FEE_RATE)
      ).to.be.revertedWith("empty question");
    });

    it("reverts on fee >= 100%", async function () {
      await expect(
        factory.createMarket(QUESTION, LIABILITY, ethers.parseEther("1"))
      ).to.be.revertedWith("fee>=100%");
    });
  });

  // ─── Market Initialization ────────────────────────────────────────────────
  describe("LMSRMarket — initialization", function () {
    it("has correct question and admin", async function () {
      expect(await market.question()).to.equal(QUESTION);
      expect(await market.admin()).to.equal(admin.address);
    });

    it("starts ACTIVE", async function () {
      expect(await market.status()).to.equal(0n); // Status.ACTIVE
    });

    it("initial prices sum to ~1 WAD", async function () {
      const pYes = await market.priceYes();
      const pNo  = await market.priceNo();
      // At qYes=qNo=0 both prices should be 0.5 each
      expect(pYes + pNo).to.be.closeTo(ethers.parseEther("1"), ethers.parseEther("0.001"));
    });

    it("poolTVL equals adminDeposit at start", async function () {
      expect(await market.poolTVL()).to.equal(await market.adminDeposit());
    });
  });

  // ─── Trading ──────────────────────────────────────────────────────────────
  describe("LMSRMarket — trading", function () {
    it("alice can buy YES shares", async function () {
      const shares = ethers.parseEther("10");
      const [cost, fee] = await market.previewTrade(true, true, shares);

      await expect(market.connect(alice).buy(true, shares, cost))
        .to.emit(market, "Trade")
        .withArgs(alice.address, true, true, shares, cost, fee);

      const pos = await market.positions(alice.address);
      expect(pos.yesShares).to.equal(shares);
    });

    it("bob can buy NO shares", async function () {
      const shares = ethers.parseEther("10");
      const [cost] = await market.previewTrade(false, true, shares);
      await market.connect(bob).buy(false, shares, cost);

      const pos = await market.positions(bob.address);
      expect(pos.noShares).to.equal(shares);
    });

    it("reverts when slippage exceeded", async function () {
      const shares = ethers.parseEther("10");
      const [cost] = await market.previewTrade(true, true, shares);
      // Pass maxCost = cost - 1 to trigger slippage
      await expect(
        market.connect(alice).buy(true, shares, cost - 1n)
      ).to.be.revertedWith("slippage exceeded");
    });

    it("alice can sell YES shares back", async function () {
      const shares = ethers.parseEther("10");
      const [buyCost] = await market.previewTrade(true, true, shares);
      await market.connect(alice).buy(true, shares, buyCost);

      const [payout] = await market.previewTrade(true, false, shares);
      const balBefore = await token.balanceOf(alice.address);
      await market.connect(alice).sell(true, shares, payout);
      const balAfter = await token.balanceOf(alice.address);

      expect(balAfter - balBefore).to.equal(payout);
    });

    it("cannot sell more shares than owned", async function () {
      await expect(
        market.connect(alice).sell(true, ethers.parseEther("1"), 0n)
      ).to.be.revertedWith("insufficient shares");
    });

    it("prices shift after buying YES", async function () {
      const pYesBefore = await market.priceYes();
      await market.connect(alice).buy(true, ethers.parseEther("50"), ethers.MaxUint256);
      const pYesAfter = await market.priceYes();
      expect(pYesAfter).to.be.gt(pYesBefore);
    });

    it("fees accumulate in adminVaultFees", async function () {
      const shares = ethers.parseEther("10");
      const [cost, fee] = await market.previewTrade(true, true, shares);
      await market.connect(alice).buy(true, shares, cost);
      expect(await market.adminVaultFees()).to.equal(fee);
    });
  });

  // ─── Admin Controls ───────────────────────────────────────────────────────
  describe("LMSRMarket — admin controls", function () {
    it("admin can pause and unpause", async function () {
      await market.connect(admin).setPaused(true);
      expect(await market.status()).to.equal(1n); // PAUSED

      await expect(
        market.connect(alice).buy(true, ethers.parseEther("1"), ethers.MaxUint256)
      ).to.be.revertedWith("market not active");

      await market.connect(admin).setPaused(false);
      expect(await market.status()).to.equal(0n); // ACTIVE
    });

    it("non-admin cannot pause", async function () {
      await expect(
        market.connect(alice).setPaused(true)
      ).to.be.revertedWith("not admin");
    });

    it("admin can update fee rate", async function () {
      const newFee = ethers.parseEther("0.05"); // 5%
      await market.connect(admin).setFeeRate(newFee);
      expect(await market.feeRate()).to.equal(newFee);
    });

    it("admin can update question", async function () {
      await market.connect(admin).setQuestion("Updated question?");
      expect(await market.question()).to.equal("Updated question?");
    });

    it("admin can withdraw fees", async function () {
      const shares = ethers.parseEther("10");
      const [cost, fee] = await market.previewTrade(true, true, shares);
      await market.connect(alice).buy(true, shares, cost);

      const balBefore = await token.balanceOf(admin.address);
      await market.connect(admin).withdrawFees(admin.address);
      const balAfter = await token.balanceOf(admin.address);

      expect(balAfter - balBefore).to.equal(fee);
      expect(await market.adminVaultFees()).to.equal(0n);
    });

    it("admin can transfer admin rights", async function () {
      await market.connect(admin).transferAdmin(alice.address);
      expect(await market.admin()).to.equal(alice.address);
    });
  });

  // ─── Resolution & Redeem ─────────────────────────────────────────────────
  describe("LMSRMarket — resolution & redeem", function () {
    beforeEach(async function () {
      // alice buys YES, bob buys NO
      const shares = ethers.parseEther("10");
      await market.connect(alice).buy(true,  shares, ethers.MaxUint256);
      await market.connect(bob).buy(false, shares, ethers.MaxUint256);
    });

    it("admin resolves YES and alice redeems", async function () {
      await market.connect(admin).resolveMarket(true);
      expect(await market.status()).to.equal(2n); // RESOLVED_YES

      const aliceShares = (await market.positions(alice.address)).yesShares;
      const balBefore = await token.balanceOf(alice.address);
      await market.connect(alice).redeem();
      const balAfter = await token.balanceOf(alice.address);

      expect(balAfter - balBefore).to.equal(aliceShares);
    });

    it("bob cannot redeem when YES wins", async function () {
      await market.connect(admin).resolveMarket(true);
      await expect(market.connect(bob).redeem()).to.be.revertedWith("no winning shares");
    });

    it("admin resolves NO and bob redeems", async function () {
      await market.connect(admin).resolveMarket(false);
      expect(await market.status()).to.equal(3n); // RESOLVED_NO

      const bobShares = (await market.positions(bob.address)).noShares;
      const balBefore = await token.balanceOf(bob.address);
      await market.connect(bob).redeem();
      const balAfter = await token.balanceOf(bob.address);

      expect(balAfter - balBefore).to.equal(bobShares);
    });

    it("cannot trade after resolution", async function () {
      await market.connect(admin).resolveMarket(true);
      await expect(
        market.connect(alice).buy(true, ethers.parseEther("1"), ethers.MaxUint256)
      ).to.be.revertedWith("market not active");
    });

    it("cannot resolve twice", async function () {
      await market.connect(admin).resolveMarket(true);
      await expect(
        market.connect(admin).resolveMarket(false)
      ).to.be.revertedWith("already resolved");
    });
  });
});
