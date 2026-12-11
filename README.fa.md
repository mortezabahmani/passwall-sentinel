# PassWall Sentinel

یک پکیج Lua + Shell برای روترهای OpenWrt که روی آن‌ها PassWall 2 اجرا می‌شود. نودها و DNSهای اشتراک را از اینترفیس WAN بنچمارک می‌کند، اندازه می‌گیرد که «الان» چند درصد از اتصال‌های جدید از داخل تونل فعال موفق عبور می‌کنند، و تغییر نود/DNS را فقط پشت یک بکاپ و با rollback خودکار اعمال می‌کند.

وقتی به کارتان می‌آید که PassWall 2 نود را فقط با ping انتخاب می‌کند و مدام حس می‌کنید «تلاش اول نمی‌رود، دومین بار می‌رود». این رفتار یعنی نود بخشی از اتصال‌های جدید را می‌اندازد؛ یک `curl` تکی آن را نصف مواقع سالم تشخیص می‌دهد.

[معماری](docs/ARCHITECTURE.fa.md) · [عیب‌یابی](docs/TROUBLESHOOTING.fa.md) · [English](README.md) · [تغییرات نسخه](CHANGELOG.md)

## پیش‌نیازها

- OpenWrt نسخهٔ 19.07 تا 25.x با PassWall 2 نصب‌شده و سالم (بک‌اند `Xray` یا `sing-box`).
- `curl` — اگر نباشد installer با `apk`/`opkg` نصبش می‌کند.
- استک معمول LuCI یعنی `uci` و `nixio`.

چیزی کامپایل نمی‌شود و روی روتر Python یا Node اجرا نمی‌شود.

## شروع سریع

نصب از داخل یک checkout کلون‌شده یا یک tarball ریلیزِ استخراج‌شده روی خود روتر انجام می‌شود. `install.sh` باید داخل همان درخت استخراج‌شده اجرا شود؛ اگر `./files` نباشد با یک پیام خطای صریح متوقف می‌شود، نه اینکه نصف‌کاره نصب کند. git ندارید؟ tarball را از [آخرین ریلیز](https://github.com/mortezabahmani/passwall-sentinel/releases/latest) بگیرید، روی روتر extract کنید و همان دستور را داخل آن بزنید.

```sh
git clone https://github.com/mortezabahmani/passwall-sentinel.git
cd passwall-sentinel
sh install.sh
```

ترتیب کار installer این است: اول با preflight سینتکس همهٔ ماژول‌های Lua و اسکریپت‌های shell را چک می‌کند، قبل از کپی هر چیزی؛ اگر `/etc/config/pwsentinel` از قبل باشد از آن در `/etc/pwsentinel/config-backup-<timestamp>.uci` بکاپ می‌گیرد؛ فایل‌ها (CLI، ماژول‌های Lua، init script، ACL مربوط به RPCD و ویوی LuCI) را در مسیرهای استاندارد کپی می‌کند و پوشهٔ `/etc/pwsentinel/` را برای بکاپ‌های ماندگار می‌سازد؛ مقادیر UCI فعلی‌تان را نگه می‌دارد و فقط آپشن‌هایی را که وجود ندارند از `defaults.lua` (با `config_migrate.lua`) اضافه می‌کند؛ سه آپشنی را که هیچ‌وقت اثری نداشتند حذف می‌کند (`test_direct_dns`، `top_dns_count`، `bypass_mark`)؛ سرویس را فعال و کش‌های LuCI را پاک می‌کند و در پایان `pwsentinel version` را به‌عنوان smoke test اجرا می‌کند.

نصب تازه با `pwsentinel.main.enabled='0'` می‌آید؛ یعنی هنوز هیچ زمانی‌بندی‌ای فعال نیست. در LuCI به **Services → PassWall Sentinel** بروید:

1. **⚡ Run Benchmark Now** — همهٔ نودها و ۵۰ DNS را بدون دست‌زدن به تونل فعال تست می‌کند. خروجی فقط یک پیشنهاد است؛ چیزی switch نمی‌شود.
2. **🩺 Health Check** — نودی را اندازه می‌گیرد که «همین الان» فعال است (بخش [Health](#health-تونل-فعال) را ببینید).
3. **✅ Apply Recommendation** — فقط وقتی رتبه‌بندی درست به نظر می‌رسد. این کار PassWall 2 را restart می‌کند، پس همهٔ کلاینت‌های LAN حدود ۴۰ ثانیه قطع می‌شوند. اول `/etc/config/passwall2` قبلی ذخیره می‌شود؛ اگر مسیر جدید تأیید نشود، اسنپ‌شات خودکار برمی‌گردد.

بعداً هم با **⏪ Rollback Snapshot** می‌توانید برگردید؛ rollback هم در پس‌زمینه با لاگ زنده اجرا می‌شود.

همین ترتیب از CLI:

```sh
pwsentinel check
pwsentinel health
pwsentinel apply
pwsentinel rollback
```

### روشن‌کردن زمان‌بندی

زمان‌بندی اختیاری و دستی است. در تب **General Settings** تیک **Enable Sentinel** را بزنید، یا از SSH:

```sh
uci set pwsentinel.main.enabled='1'
uci commit pwsentinel
/etc/init.d/pwsentinel restart
```

این کار دو خط cron می‌سازد: بنچمارک طبق `check_interval` و دیده‌بان طبق `failsafe_check_interval`. حتی در این حالت هم دیده‌بان فقط **گزارش** می‌دهد، مگر اینکه failover خودکار یا bypass اضطراری را جداگانه روشن کنید (هر دو پیش‌فرض خاموش‌اند — بخش [دیده‌بان](#دیده‌بان-و-زمان‌بندی)).

## اجزا چطور به هم وصل می‌شوند

نیمهٔ بالا مسیر پیشنهاد تا اعمال است:

۱. باکس `check` روی اینترفیس WAN و بیرون از تونل فعال، رتبه‌بندی می‌سازد و در `latest_benchmark.json` و UCI می‌نویسد.
۲. باکس `apply.lua` (دستی از UI/CLI، یا با `auto_apply` داخل خود check) اول اسنپ‌شات می‌گیرد، بعد نود و DoH و DNS مستقیمِ تأییدشده با UDP را ست و PassWall 2 را restart می‌کند؛ اگر verify رد شود، باکس rollback اسنپ‌شات را برمی‌گرداند.

نیمهٔ پایین مستقل از این ترتیب است: `health.lua` هر وقت اجرا شود تونل زنده را پروب می‌کند و `failsafe.sh` فقط روی نرخ پایینِ تأییدشده واکنش نشان می‌دهد؛ failover (فقط در صورت opt-in) از لبهٔ راست برمی‌گردد به همان `apply.lua`.

```text
  ┌────────────────────────────────────────────┐
  │  check (node_bench + dns_bench)            │
  │  WAN iface, outside the active tunnel      │
  └────────────────────────────────────────────┘
                         │ ranking + best_*
                         ▼
  ┌────────────────────────────────────────────┐
  │  latest_benchmark.json + UCI best_*        │
  └────────────────────────────────────────────┘
                         │ apply: manual, or auto_apply
                         ▼
  ┌────────────────────────────────────────────┐
  │  apply.lua                                 │
  │  snapshot first; set node / DoH /          │◀─────────────┐
  │  direct DNS (UDP-verified only)            │              │
  └────────────────────────────────────────────┘              │
                         │ commit UCI, restart                │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  restart PassWall 2, then verify           │              │
  │  ok: keep new node · fail: rollback        │              │
  └────────────────────────────────────────────┘              │
                         │ fail: restore snapshot             │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  on verify fail: restore snapshot          │              │
  │  + restart                                 │              │
  └────────────────────────────────────────────┘              │
                         │ previous node live again           │ failover (opt-in)
                         ▼                                    │ reuses apply path
  ┌────────────────────────────────────────────┐              │
  │  active tunnel (live node now)             │              │
  └────────────────────────────────────────────┘              │
                         │ probed by                          │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  health.lua                                │              │
  │  N HTTPS probes, success rate, verdict     │              │
  │  HEALTHY / DEGRADED / BROKEN / LINK_DOWN   │              │
  └────────────────────────────────────────────┘              │
                         │ health.json; exit 0/2/3/4/75       │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  failsafe.sh (cron watchdog)               │              │
  │  hysteresis on confirmed low rate          │──────────────┘
  │  LINK_DOWN or exit 75: log only            │
  └────────────────────────────────────────────┘
```

بر اساس کد فعلی `main.lua` و `apply.lua` و `health.lua` و `failsafe.sh`؛ ترتیب health یک توالی اجباری نیست و نمونه‌گیری می‌تواند قبل یا بعد از هر قدم بالا انجام شود.

### بنچمارک

`node_bench.lua` دو فاز دارد:

- **فاز ۱** برای هر نود دو اتصال TCP غیرمسدودکننده باز می‌کند، متصل به `direct_interface` (پیش‌فرض `wan`) با `SO_BINDTODEVICE`، و میانگین RTT و جیتر (`|rtt2 − rtt1|`) را ثبت می‌کند.
- **فاز ۲** سریع‌ترین کاندیدها را از طریق یک SOCKS5 موقت که خود PassWall 2 بالا می‌آورد (`app.sh run_socks` روی `127.0.0.1` با پورت یکتا به‌ازای هر پروسه) تست عمیق می‌کند و TTFB واقعی را اندازه می‌گیرد. تا وقتی `max_nodes_to_test` نود سالم پیدا شود یا `max_nodes_to_test × 6` کاندید امتحان شده باشند ادامه می‌دهد. کاندیدها به ترتیب ping به‌علاوهٔ جریمهٔ CPU تست عمیق می‌شوند تا ترانسپورت‌های سبک (ws/raw/httpupgrade) قبل از grpc/xhttp/h3 بیایند — در اشتراک‌های CDN، ping به‌تنهایی کل بودجهٔ تلاش را روی ترانسپورت‌های سنگین می‌سوزاند.

هر کاندید سالم یک امتیاز ترکیبی می‌گیرد (کمتر = بهتر):

```text
score = TTFB×0.5 + tcp_rtt×0.3 + jitter×0.5 + cpu_penalty
```

| ترانسپورت/پروتکل | جریمه |
| :--- | ---: |
| `raw` / `tcp` / `ws` / `httpupgrade` (VLESS، Trojan) | 0 |
| `vmess` | +80 |
| `xhttp` / `splithttp` | +100 |
| `grpc` | +120 |
| `quic` / `h3` / `hysteria` | +180 |

این جریمه برای CPUهای ضعیف مثل ARMv7 با فرکانس ۷۱۶MHz است؛ آنجا ping پایین روی یک ترانسپورت سنگین زیر بار باز هم CPU را خفه می‌کند.

دو رفتار مهم:

- اگر **هیچ** نودی تست عمیق را رد کند، بازمانده‌های فاز ۱ با وضعیت `TCP_ONLY` نمایش داده می‌شوند تا جدول خالی نماند — اما هرگز به‌عنوان نود پیشنهادی ذخیره یا auto-apply نمی‌شوند. `TCP_ONLY` یعنی «TCP وصل می‌شود؛ مسیر پراکسی خودش تأیید نشده».
- فاز ۱ خودِ *endpoint* نود را اندازه می‌گیرد که برای نودهای CDN‌دار لبهٔ CDN نزدیک شماست. پس همهٔ نودهای CDN سریع و تقریباً یکسان دیده می‌شوند. این رتبه‌بندی یک shortlist است، نه حکم نهایی؛ حکم نهایی را health می‌دهد که از تونل واقعی رد می‌شود.

`dns_bench.lua` هر ۵۰ ریزالور `dns_list.lua` (۴۰ خارجی، ۱۰ ایرانی) را سه‌جوره روی WAN تست می‌کند: UDP 53 خام (payload پاسخ برای پیشوندهای معروف آی‌پی جعلی `188.114.98.*`، `10.10.34.*`، `10.10.35.*` بررسی و با برچسب `POISONED` رد می‌شود)، handshake روی TCP 53، و زمان‌سنجی DoH روی ۴۴۳. ریزالورهای داخلی فقط برای اطلاع تست می‌شوند و مگر با `use_domestic_as_primary='1'` به‌عنوان primary انتخاب نمی‌شوند.

### Health: تونل فعال

`health.lua` به تعداد `health_probe_count` (پیش‌فرض ۶) درخواست HTTPS از داخل تونلی می‌فرستد که همان لحظه فعال است و نرخ موفقیت را گزارش می‌کند. هر شکست از روی exit code و تایمینگ curl دسته‌بندی می‌شود:

| برچسب | معنی |
| :--- | :--- |
| `RESET` | ریست اتصال (curl 56) |
| `TLS_FAIL` | شکست handshake در TLS ‏(35) |
| `TIMEOUT` | تایم‌اوت اتصال/کل (28) |
| `DNS_FAIL` | شکست resolve ‏(6) |
| `CONNECT_REFUSED`، `EMPTY_REPLY`، `SEND_FAIL`، `ERR_<n>` | همان شکست curl |
| `..._AT_PROXY` | اتصال TCP زیر ۱۰۰ms به‌صورت لوکال پذیرفته شده و بعد مرده — همان امضای «تلاش اول نمی‌رود» |

حکم‌ها: در `health_min_success_pct` (پیش‌فرض ۸۰) یا بالاتر `HEALTHY`، در `health_degrade_pct` (پیش‌فرض ۵۰) یا بالاتر `DEGRADED`، وگرنه `BROKEN`. اگر baseline لینک (اینترفیس WAN/گیتوی/ICMP) پایین باشد **و** پروب‌ها هم شکست خورده باشند، حکم `LINK_DOWN` می‌شود — قطعی LTE هیچ‌وقت «نود خراب» گزارش نمی‌شود. ترتیب مهم است: نرخ موفقیت بالای پروب‌ها روی گیتوی ساکت در ICMP می‌چربد، چون ترافیکی که واقعاً از تونل رد شده شاهد قوی‌تری از یک ping است.

هر سیکل در `/var/run/pwsentinel/health_history.tsv` ثبت می‌شود؛ کارت کیفیت در LuCI بیست نمونهٔ آخر را به‌صورت sparkline نشان می‌دهد و وقتی نمونهٔ جدیدی از cron رسید، هر ۳۰ ثانیه خودش را تازه می‌کند، لازم نیست صفحه را reload کنید. اگر هدفی دو سیکل پیاپی شکست بخورد و بقیه موفق باشند، ۳۰ دقیقه قرنطینه می‌شود تا یک endpoint فیلترشده نرخ را خراب نکند (همیشه حداقل دو هدف در چرخش می‌مانند).

کدهای خروج: `0` سالم، `2` degraded، `3` broken، `4` لینک پایین، `75` رد شده چون اجرای دیگری قفل sampler را دارد.

### Apply و rollback

`apply.lua` اول ورودی‌ها را اعتبارسنجی می‌کند، بعد از `/etc/config/passwall2` در `/etc/pwsentinel/backup_passwall2.uci` اسنپ‌شات می‌گیرد (mode 600، نسل قبلی به‌صورت `backup_passwall2.prev.uci` نگه داشته می‌شود، و برای سازگاری در مسیر قدیم `/var/run` هم mirror می‌شود)، طبق `default_node` و DoH ریموت و DNS مستقیم را ست می‌کند — DNS مستقیم **فقط** وقتی اعمال می‌شود که ریزالور برنده تست poison روی UDP را رد کرده باشد (در `best_direct_dns_protocol` ذخیره می‌شود؛ برندهٔ TCP-only یا DoH-only فقط پیشنهاد می‌ماند) — commit و restart می‌کند و پروب می‌زند تا دو درخواست HTTPS موفق شود یا ۲۵ ثانیه بگذرد. در شکست، اسنپ‌شات برمی‌گردد و دوباره restart می‌شود.

`pwsentinel rollback` اسنپ‌شات را برمی‌گرداند و restart می‌کند. در LuCI هم پس‌زمینه اجرا می‌شود تا restart چهل‌ثانیه‌ای به تایم‌اوت rpcd بخورد.

### دیده‌بان و زمان‌بندی

`/etc/init.d/pwsentinel` فقط `/etc/crontabs/root` را مدیریت می‌کند: یک خط بنچمارک (`check_interval`) و یک خط دیده‌بان (`failsafe_check_interval` با مقادیر 1m/2m/5m/10m). خاموش‌کردن اپ هر دو خط را حذف و cron را reload می‌کند.

`failsafe.sh` دستور `pwsentinel health` را اجرا و روی حکم آن با هیسترزیس (`health_confirm_cycles` سیکل کم‌کیفیت متوالی) عمل می‌کند:

1. `LINK_DOWN` یا نمونهٔ ردشده به‌خاطر قفل (exit 75): فقط log، بدون اقدام.
2. کیفیت پایینِ تأییدشده و `health_auto_failover='1'`: از آخرین بنچمارک، نود بعدی‌ای که هم تست عمیق را رد کرده و هم هنوز در PassWall 2 وجود دارد انتخاب، مسیر جدید دوباره نمونه‌برداری و اگر به آستانهٔ سالم نرسد rollback می‌شود. تلاش ناموفق یک cooldown سی‌دقیقه‌ای می‌گذارد تا upstream مرده هر سیکل PassWall 2 را restart نکند.
3. هنوز خراب تا `failsafe_loss_threshold` و `failsafe_emergency_disable='1'` (هر دو گیت پیش‌فرض خاموش‌اند): PassWall 2 موقتاً غیرفعال می‌شود. قبل از آن یک marker ماندگار در `/etc/config/.pwsentinel_bypass` نوشته می‌شود؛ تایمر جداشده بعد از `failsafe_recover_after` دقیقه PassWall 2 را دوباره روشن می‌کند و اگر روتر در این بازه reboot شود، init script در استارت marker را می‌بیند و فعالش می‌کند. پس bypass نمی‌تواند از یک reboot جان سالم به در ببرد.

## مرجع دستورها (`pwsentinel`)

| دستور | کار |
| :--- | :--- |
| `pwsentinel check [--auto\|--quiet]` | بنچمارک کامل + ممیزی DNS؛ گزارش و پیشنهادها را ذخیره می‌کند. `--auto` یعنی خودش apply هم می‌کند. `--quiet` جدول‌های per-node/per-DNS را پنهان می‌کند (خلاصه و مراحل apply همچنان چاپ می‌شوند). |
| `pwsentinel health [--json\|--quiet\|--failover]` | یک نمونهٔ کیفیت از تونل فعال. `--failover` فقط وقتی `health_auto_failover='1'` باشد عمل می‌کند. |
| `pwsentinel status` | نود/DoH فعال، حالت، آخرین اجرا، پیشنهادهای اخیر. |
| `pwsentinel apply` | اعمال پیشنهاد ذخیره‌شده با اسنپ‌شات، restart، تأیید و rollback. |
| `pwsentinel rollback` | برگرداندن اسنپ‌شات و restart پاس‌وال. |
| `pwsentinel test-nodes` | فقط بنچمارک نودها (روی `direct_interface` و `max_nodes_to_test` تنظیم‌شده). |
| `pwsentinel test-dns` | فقط ممیزی DNS. |
| `pwsentinel failsafe` | یک سیکل دیده‌بان. |
| `pwsentinel start-bench` / `bench-status` | بنچمارک پس‌زمینه برای LuCI؛ خروجی `OK`/`ALREADY_RUNNING` و وضعیت `RUNNING`/`IDLE`. |
| `pwsentinel start-health` / `health-status` | نمونهٔ کیفیت پس‌زمینه. |
| `pwsentinel start-apply` / `apply-status` | apply پس‌زمینه. |
| `pwsentinel start-rollback` / `rollback-status` | rollback پس‌زمینه. |
| `pwsentinel version` | رشتهٔ نسخه. |

دستور یا آپشن ناشناخته با کد ۱ خارج می‌شود.

## تنظیمات (`/etc/config/pwsentinel`)

```uci
config settings 'main'
    option enabled '0'                  # ۱: زمان‌بندی cron بنچمارک و دیده‌بان
    option auto_apply '0'               # ۱: خود check برنده را اعمال می‌کند
    option check_interval '6h'          # cron بنچمارک: 1h 2h 6h 12h 1d 1w
    option max_nodes_to_test '5'        # تست عمیق تا این تعداد نود سالم
    option direct_interface 'wan'       # اینترفیس پروب‌های مستقیم
    option failsafe_enabled '1'         # دیده‌بان روشن/خاموش
    option failsafe_check_interval '2m' # cron دیده‌بان: 1m 2m 5m 10m
    option failsafe_loss_threshold '3'  # سیکل تأییدشده قبل از bypass اختیاری
    option failsafe_emergency_disable '0' # ۱: اجازهٔ bypass موقت (بالا را ببینید)
    option failsafe_recover_after '15'  # دقیقه تا روشن‌شدن خودکار بعد از bypass
    option health_probe_count '6'       # پروب در هر سیکل (۲ تا ۱۲)
    option health_min_success_pct '80'  # مساوی یا بالاتر = HEALTHY
    option health_degrade_pct '50'      # مساوی یا بالاتر = DEGRADED، پایین‌تر = BROKEN
    option health_confirm_cycles '2'    # هیسترزیس قبل از هر اقدام
    option health_history_size '720'    # نمونه‌های نگهداشته‌شده (۷۲۰ یعنی تقریباً یک روز در بازهٔ ۲ دقیقه)
    option health_auto_failover '0'     # ۱: اجازهٔ switch در health --failover
    option health_targets 'https://cp.cloudflare.com/generate_204,https://www.google.com/generate_204,https://connectivitycheck.gstatic.com/generate_204'
    option use_domestic_as_primary '0'  # ۱: DNS داخلی مجاز به primary شدن (توصیه نمی‌شود)
    # وضعیت‌هایی که check می‌نویسد (دستی ویرایششان نکنید):
    option last_run_time ''
    option best_node_id ''
    option best_node_name ''
    option best_doh_url ''
    option best_doh_ip ''
    option best_direct_dns ''
    option best_direct_dns_protocol ''
```

مقادیر در کد به بازه‌های امن clamp می‌شوند (تعداد پروب ۲ تا ۱۲، ترتیب درصدها degrade < healthy و…) تا اشتباه تایپی در UCI به یک `BROKEN` کاذب تبدیل نشود و به پیش‌فرض برگردد. پیش‌فرض‌های shipped در `files/usr/share/pwsentinel/defaults.lua` زندگی می‌کنند و `scripts/check.sh` بررسی می‌کند که آن‌ها، این فایل، پیش‌فرض‌های فرم LuCI و fallbackهای `failsafe.sh` همه با هم یکی باشند.

## فایل‌های وضعیت

وضعیت زمان اجرا در `/var/run/pwsentinel/` است (tmpfs — بعد از reboot پاک می‌شود، عمداً):

| فایل | محتوا |
| :--- | :--- |
| `latest_benchmark.json` | گزارش بنچمارک خوانده‌شده توسط LuCI |
| `health.json` | آخرین نمونهٔ کیفیت (حکم، نرخ، خطاها، ۲۰ ردیف آخر تاریخچه، baseline لینک) |
| `health_history.tsv` | هر نمونه یک ردیف: زمان، ok، total، نرخ، حکم، نود |
| `health_streak`، `health_quarantine`، `health_cooldown` | کتاب‌داری sampler |
| `benchmark.log/.pid`، `apply.log/.pid`، `health.log/.pid`، `rollback.log/.pid` | لاگ جاب‌های پس‌زمینه و poll پنل |
| `failsafe_triggered` | نشانگر هنگام فعال‌بودن bypass اضطراری |

فایل‌های ماندگار: ‏`/etc/pwsentinel/backup_passwall2.uci` (به‌همراه `.prev.uci`)، ‏`/etc/config/.pwsentinel_bypass` (فقط هنگام bypass فعال) و ‏`/etc/pwsentinel/config-backup-<timestamp>.uci` (بکاپ installer از UCI قبلی pwsentinel شما).

## محدودیت‌هایی که باید بدانید

- sampler کیفیت، اتصال‌های **جدید** را اندازه می‌گیرد. سشن‌های موجود روی نود خراب تا reconnect کار می‌کنند؛ دقیقاً همان چیزی که کاربر به‌صورت «با retry درست شد» حس می‌کند.
- فاز ۱ بنچمارک *endpoint* نود را اندازه می‌گیرد. در اشتراک‌های CDN‌دار همهٔ endpointها روی لبه‌های نزدیک CDN نشسته‌اند، پس فاز ۱ نمی‌تواند جداشان کند — فاز ۲ و نرخ health می‌توانند.
- اگر همهٔ کاندیدهای اشتراک روی یک upstream خراب مشترک باشند (مثلاً یک worker CDN)، هیچ switchی داخل همان مجموعه نرخ را درست نمی‌کند. sampler صادقانه `DEGRADED`/`BROKEN` می‌گوید؛ راه‌حل upstream دیگری است، نه failover بیشتر.
- restart های PassWall 2 حدود ۴۰ ثانیه طول می‌کشند و همهٔ کلاینت‌ها را می‌اندازند. این هزینهٔ apply و failover و rollback است و به همین دلیل failover خودکار اختیاری است.
- امتیازدهی `9999`مانند یک هیوریستیک رتبه‌بندی برای CPUهای ضعیف است، نه مدل ظرفیت. روی روتر قوی بیشتر کارش مرتب‌کردن بر اساس TTFB است.

## مستندات بیشتر

- [معماری](docs/ARCHITECTURE.fa.md) — اینترفیس ماژول‌ها، اسکیمای JSON، قفل‌ها، ACL.
- [عیب‌یابی](docs/TROUBLESHOOTING.fa.md) — خطاهای دسترسی، کارت‌های کهنه، `LINK_DOWN` در برابر `BROKEN`، بازیابی bypass، مشکلات rollback.
- [مشارکت](CONTRIBUTING.md) — ‏`scripts/check.sh` و تست‌های واحد، نحوهٔ بریدن ریلیز به‌صورت لوکال (بدون GitHub Actions) و احتیاط‌های تست روی روتر.

## لایسنس

CC BY-NC-SA 4.0 — استفادهٔ شخصی، اجتماعی و آموزشی؛ بدون فروش تجاری یا بسته‌بندی پولی؛ با ذکر نام و لینک به `mortezabahmani/passwall-sentinel`. متن کامل در [LICENSE](LICENSE).
