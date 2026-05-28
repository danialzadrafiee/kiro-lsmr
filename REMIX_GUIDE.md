# راهنمای تست LMSRMarket در Remix

## ۱. آپلود فایل

1. به [remix.ethereum.org](https://remix.ethereum.org) برو
2. در پنل چپ، روی آیکون **File Explorer** کلیک کن
3. فایل `LMSRMarket.sol` رو آپلود کن (یا محتوا رو paste کن)

---

## ۲. کامپایل

1. برو به تب **Solidity Compiler** (آیکون S)
2. نسخه: **`0.8.20`** یا بالاتر
3. **Enable optimization** رو فعال کن (200 runs) — چون ln/exp گران‌اند
4. دکمه **Compile LMSRMarket.sol** رو بزن
5. باید بدون خطا کامپایل بشه ✅

---

## ۳. Deploy مرحله‌به‌مرحله

### گام ۱ — Deploy MockToken

در تب **Deploy & Run**:
- Environment: **Remix VM (Cancun)**
- Contract: **`MockToken`**
- → **Deploy**
- آدرس contract رو کپی کن → `TOKEN_ADDRESS`

### گام ۲ — Mint توکن برای Admin

روی MockToken deployed کلیک کن، تابع **`mint`** رو صدا بزن:
```
amount: 1000000000000000000000   ← (1000 توکن = 1000 × 1e18)
```

### گام ۳ — Deploy LMSRMarket

- Contract: **`LMSRMarket`**
- پارامترهای constructor:

| پارامتر | مقدار نمونه | توضیح |
|---|---|---|
| `_token` | `TOKEN_ADDRESS` | آدرس MockToken |
| `_liabilityWAD` | `500000000000000000000` | 500 توکن (ریسک max) |
| `_feeRateWAD` | `20000000000000000` | 2% fee |
| `_question` | `"Will SpaceX reach Mars by 2028?"` | سوال بازار |

⚠️ **قبل از Deploy**: باید به contract اجازه بدی توکن بکشه:

روی MockToken → تابع **`approve`**:
```
spender: <آدرس LMSRMarket بعد از deploy>
amount:  500000000000000000000
```

> چون آدرس LMSRMarket قبل از deploy مشخص نیست، ابتدا deploy کن،
> سپس approve رو بزن، و دوباره constructor رو با همان آدرس اجرا کن.
> (یا از Remix Scripting استفاده کن — ر.ک. گام ۵)

---

## ۴. تست توابع

### بررسی قیمت اولیه
```
priceYes() → باید ≈ 500000000000000000 (0.5 = 50%) باشه
priceNo()  → باید ≈ 500000000000000000 (0.5 = 50%) باشه
```

### خرید YES (با account دیگری)

اول آدرس account رو عوض کن (dropdown بالای Remix)، mint کن:
```
MockToken.mint(10000000000000000000000)   ← 10,000 توکن
MockToken.approve(<آدرس LMSRMarket>, 10000000000000000000000)
```

سپس:
```
LMSRMarket.buy(
  isYes:   true,
  shares:  100000000000000000000,   ← 100 shares
  maxCost: 60000000000000000000     ← حداکثر 60 توکن می‌پردازم
)
```

### بررسی قیمت بعد از خرید
```
priceYes() → باید > 0.5 شده باشه (قیمت YES بالا رفت)
```

### Preview قبل از معامله
```
LMSRMarket.previewTrade(
  isYes:  true,
  isBuy:  true,
  shares: 100000000000000000000
)
→ returns: (cost, fee, avgPrice)
```

### فروش YES
```
LMSRMarket.sell(
  isYes:      true,
  shares:     50000000000000000000,   ← 50 shares
  minPayout:  20000000000000000000    ← حداقل 20 توکن می‌خوام
)
```

---

## ۵. Resolve و Payout

### Admin بازار رو ببنده (با account اول/admin)
```
LMSRMarket.resolveMarket(resolveYes: true)
```

### هر winner بازخرید کنه
```
LMSRMarket.redeem()
→ مقدار yesShares به حساب منتقل می‌شه
```

### Admin باقیمانده رو برداره
```
LMSRMarket.adminWithdraw()
```

---

## ۶. چک‌های مهم

| تابع | انتظار |
|---|---|
| `b()` | `≈ 721347520444481703711` برای liability=500 |
| `poolTVL()` | بعد از هر buy باید بالا بره |
| `adminVaultFees()` | باید تجمیع بشه |
| `liveAdminPnL()` | می‌تونه منفی باشه (طبیعیه) |
| `totalVolume()` | حجم کل معاملات |

---

## ۷. نکات مهم WAD

همه اعداد باید **× 1e18** باشن:

```
100 توکن   = 100 * 10**18 = 100000000000000000000
0.5 = 50%  =       5 * 10**17 = 500000000000000000
2% fee     =       2 * 10**16 = 20000000000000000
```

---

## ۸. ساختار کلی کد

```
LMSRMarket.sol
├── FixedPointMath   — کتابخانه ln() و exp() با fixed-point 18 رقم
├── LMSRMath         — getCost(), getPrice(), logSumExp()
├── LMSRMarket       — قرارداد اصلی
│   ├── constructor  — deploy + واریز admin
│   ├── buy()        — خرید YES/NO
│   ├── sell()       — فروش YES/NO
│   ├── previewTrade() — پیش‌نمایش بدون اجرا
│   ├── resolveMarket() — بستن بازار (فقط admin)
│   ├── redeem()     — برداشت جایزه winners
│   └── adminWithdraw() — برداشت باقیمانده توسط admin
└── MockToken        — توکن آزمایشی برای Remix
```
