# 帝雉可攜版（dizhi_portable）

<p align="center">
  <img src="assets/dizhi-logo.png" alt="帝雉 dizhi_portable Logo" width="220" />
</p>

<p align="center">
  <img src="assets/dizhi-hero.png" alt="帝雉 dizhi_portable — 純 SQL / PL/pgSQL 商業分攤、台灣營業稅、累進費率、分期攤還與中文大寫金額" width="760" />
</p>

**台灣野生動物 × PostgreSQL 擴充家族第 10 號成員（純 SQL / PL/pgSQL 可攜版）**

Rust / `pgrx` 擴充 **[dizhi（帝雉）](https://github.com/bunko666-cloud/dizhi) 0.2.0** 的純 SQL / PL/pgSQL 可攜版：提供精確商業分攤、台灣 5% 營業稅拆算與外加、累進階梯費率與實質有效費率、等額本息攤還、NPV／CAGR、台灣中文大寫金額、對帳差異分析與按日比例計費。

適用於無法上傳 C / Rust `.so` 的託管 PostgreSQL（Amazon RDS、Aurora、Google Cloud SQL、AlloyDB、Azure Database for PostgreSQL、Supabase、Neon）。只使用 PostgreSQL 內建的 `numeric`、`jsonb` 與 PL/pgSQL，**不需要任何外部擴充、不需要編譯器、不需 superuser（plain SQL／`pg_tle` 模式）**，完整支援 **PostgreSQL 14–19**。

## 公開函式（19 支，與 Rust `dizhi 0.2.0` 同名、同簽章、同預設值、同屬性）

| # | 分組 | 函式簽章 | 屬性 |
|---:|---|---|---|
| 1 | A 分攤與捨入 | `dizhi_allocate_exact(total numeric, weights numeric[], scale integer DEFAULT 0) -> numeric[]` | IMMUTABLE STRICT PARALLEL SAFE |
| 2 | A 分攤與捨入 | `dizhi_allocate_equal(total numeric, parts integer, scale integer DEFAULT 0) -> numeric[]` | IMMUTABLE STRICT PARALLEL SAFE |
| 3 | A 分攤與捨入 | `dizhi_round_half_even(val numeric, scale integer DEFAULT 0) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 4 | A 分攤與捨入 | `dizhi_round_tw_tax(val numeric) -> bigint` | IMMUTABLE STRICT PARALLEL SAFE |
| 5 | B 營業稅與費率 | `dizhi_tw_vat_split(gross_amount numeric, tax_rate numeric DEFAULT 0.05) -> jsonb` | IMMUTABLE STRICT PARALLEL SAFE |
| 6 | B 營業稅與費率 | `dizhi_tw_vat_add(net_amount numeric, tax_rate numeric DEFAULT 0.05) -> jsonb` | IMMUTABLE STRICT PARALLEL SAFE |
| 7 | B 營業稅與費率 | `dizhi_tiered_fee(amount numeric, brackets numeric[], rates numeric[]) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 8 | B 營業稅與費率 | `dizhi_effective_rate(amount numeric, brackets numeric[], rates numeric[]) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 9 | C 攤還與現值 | `dizhi_pmt(principal numeric, annual_rate numeric, periods integer, scale integer DEFAULT 0) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 10 | C 攤還與現值 | `dizhi_amortize_summary(principal numeric, annual_rate numeric, periods integer, scale integer DEFAULT 0) -> jsonb` | IMMUTABLE STRICT PARALLEL SAFE |
| 11 | C 攤還與現值 | `dizhi_amortize_period(principal numeric, annual_rate numeric, periods integer, target_period integer, scale integer DEFAULT 0) -> jsonb` | IMMUTABLE STRICT PARALLEL SAFE |
| 12 | C 攤還與現值 | `dizhi_npv(rate numeric, cashflows numeric[]) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 13 | C 攤還與現值 | `dizhi_cagr(begin_val numeric, end_val numeric, years numeric) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 17 | C 攤還與現值 | `dizhi_irr(cashflows numeric[], guess numeric DEFAULT 0.1) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 18 | C 攤還與現值 | `dizhi_xirr(cashflows numeric[], dates date[], guess numeric DEFAULT 0.1) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 19 | C 攤還與現值 | `dizhi_mirr(cashflows numeric[], finance_rate numeric, reinvest_rate numeric) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |
| 14 | D 台灣商務帳務 | `dizhi_tw_amount_upper(amount bigint) -> text` | IMMUTABLE STRICT PARALLEL SAFE |
| 15 | D 台灣商務帳務 | `dizhi_reconcile_diff(expected numeric, actual numeric, tolerance numeric DEFAULT 0) -> jsonb` | IMMUTABLE STRICT PARALLEL SAFE |
| 16 | D 台灣商務帳務 | `dizhi_prorate_days(amount numeric, used_days integer, total_days integer, scale integer DEFAULT 0) -> numeric` | IMMUTABLE STRICT PARALLEL SAFE |

## 三種安裝方式

### 1. Plain SQL（最通用，免 superuser，RDS / Supabase / AlloyDB 直接執行）

```bash
psql -X -v ON_ERROR_STOP=1 -d YOURDB -f sql/dizhi_portable--0.2.0.sql
```

### 2. `pg_tle`（Amazon RDS / Aurora 託管擴充模式）

```bash
psql -X -v ON_ERROR_STOP=1 -d YOURDB -f sql/dizhi_portable_pgtle.sql
psql -X -v ON_ERROR_STOP=1 -d YOURDB -c "CREATE EXTENSION dizhi_portable;"
```

### 3. 檔案系統 `CREATE EXTENSION`（自建主機）

```bash
EXTDIR=$(pg_config --sharedir)/extension
sudo cp dizhi_portable.control sql/dizhi_portable--0.2.0.sql "$EXTDIR/"
psql -X -v ON_ERROR_STOP=1 -d YOURDB -c "CREATE EXTENSION dizhi_portable;"
```

## 三路 Oracle 一致性證明（PostgreSQL 19.0 + `pg_tle 1.5.3`）

在同一個 PostgreSQL 19.0 實例中同時載入：
1. **Rust 原生版 `dizhi 0.1.0`**（`dizhi_rust`）
2. **標準擴充版 `dizhi_portable 0.1.0`**（`dp_std`）
3. **`pg_tle 1.5.3` 託管版 `dizhi_portable 0.1.0`**（`dp_tle`）

執行 `tests/oracle_3way.sql`（完整紀錄見 `results/pg19_oracle_3way.log`）：

| 類別 | 測試向量數 | 三路完全一致 | 差異數 |
|---|---:|---:|---:|
| `pg_proc` Catalog 屬性對齊（16 支全 `IMMUTABLE STRICT PARALLEL SAFE`） | 3 | 3 | 0 |
| 16 支函式全量隨機＋邊界向量（`::text` 位元級完全一致） | 1,820 | 1,820 | 0 |
| 錯誤契約一致性（`SQLSTATE 22023`） | 51 | 51 | 0 |
| `STRICT` NULL 行為一致性（全 16 支） | 16 | 16 | 0 |
| `GENERATED ALWAYS AS (...) STORED` 與 Expression Index | 4 | 4 | 0 |
| **合計** | **1,894** | **1,894** | **0** |

**1,894 / 1,894 向量（5,682 次三路求值）100% `::text` 位元一致、0 失敗。**

## CI 矩陣（PostgreSQL 14–19）

GitHub Actions 於每次程式碼推送自動在 **PostgreSQL 14、15、16、17、18、19** 六個主版本上，逐一驗證 **plain SQL**、**filesystem `CREATE EXTENSION`**、**`pg_tle 1.5.3`** 三種安裝模式（共 18 種組合），每種組合皆執行 171 項功能與整合檢查（`tests/verify_portable.sql`）與乾淨解除安裝驗證。

## 授權

Apache License 2.0（見 [LICENSE](LICENSE)）。
