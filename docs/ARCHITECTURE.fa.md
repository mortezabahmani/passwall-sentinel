# معماری

اینکه تکه‌ها چطور به هم وصل‌اند، هر ماژول چه قراردادی با صداکننده‌اش دارد و لبه‌های تیز کجاست. رفتار از دید کاربر در [README فارسی](../README.fa.md) است؛ اینجا برای خواندن کد است.

## نقشهٔ فایل‌ها

| در مخزن | روی روتر | نقش |
| :--- | :--- | :--- |
| `files/usr/bin/pwsentinel` | `/usr/bin/pwsentinel` | dispatch CLI؛ لانچر جاب‌های پس‌زمینه (`start-*`/`*-status`) |
| `files/usr/share/pwsentinel/main.lua` | `/usr/share/pwsentinel/main.lua` | نقطهٔ ورود: `check`، `apply`، `rollback`، `status`، `test-nodes`، `test-dns`، `health`، `failsafe` |
| `files/usr/share/pwsentinel/json.lua` | `/usr/share/pwsentinel/json.lua` | تنها encoder نسخهٔ JSON (و نویسندهٔ اتمیک JSON) برای همهٔ ماژول‌ها |
| `files/usr/share/pwsentinel/state.lua` | `/usr/share/pwsentinel/state.lua` | مسیرهای مشترک وضعیت، نوشتن اتمیک متن، ساخت پوشهٔ وضعیت |
| `files/usr/share/pwsentinel/net.lua` | `/usr/share/pwsentinel/net.lua` | پروب‌های مشترک TCP/curl و دسته‌بندی خطاهای curl |
| `files/usr/share/pwsentinel/defaults.lua` | `/usr/share/pwsentinel/defaults.lua` | تنها منبع حقیقت پیش‌فرض‌های UCI |
| `files/usr/share/pwsentinel/config_migrate.lua` | `/usr/share/pwsentinel/config_migrate.lua` | ادغام UCI هنگام آپگرید (پرکردن غایب‌ها، حذف آپشن‌های مرده) |
| `files/usr/share/pwsentinel/node_bench.lua` | `/usr/share/pwsentinel/node_bench.lua` | تستر دوفازی نود (TCP/jitter روی WAN، بعد TTFB با SOCKS5 موقت) |
| `files/usr/share/pwsentinel/dns_bench.lua` | `/usr/share/pwsentinel/dns_bench.lua` | ممیزی WAN پنجاه ریزالور (چک poison روی UDP، ‏TCP 53، زمان‌سنجی DoH) |
| `files/usr/share/pwsentinel/dns_list.lua` | `/usr/share/pwsentinel/dns_list.lua` | جدول ۴۰ خارجی + ۱۰ ایرانی |
| `files/usr/share/pwsentinel/apply.lua` | `/usr/share/pwsentinel/apply.lua` | اسنپ‌شات، اعمال نود/DoH/DNS مستقیم، restart، تأیید، rollback |
| `files/usr/share/pwsentinel/health.lua` | `/usr/share/pwsentinel/health.lua` | سمپلر کیفیت تونل فعال؛ failover محافظت‌شدهٔ اختیاری |
| `files/usr/share/pwsentinel/failsafe.sh` | `/usr/share/pwsentinel/failsafe.sh` | دیده‌بان نرخ‌محور با هیسترزیس و bypass اختیاری |
| `files/etc/config/pwsentinel` | `/etc/config/pwsentinel` | تنظیمات UCI + آخرین پیشنهادها |
| `files/etc/init.d/pwsentinel` | `/etc/init.d/pwsentinel` | نگهداری cron + بازیابی bypass هنگام start |
| `files/usr/share/luci/menu.d/luci-app-pwsentinel.json` | همان مسیر | ورودی منوی LuCI ‏(`Services → PassWall Sentinel`، ترتیب 55) |
| `files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json` | همان مسیر | ACL مربوط به RPCD برای صفحه |
| `files/www/luci-static/resources/view/pwsentinel/overview.js` | همان مسیر | ویوی LuCI |

## اینترفیس ماژول‌ها

هر ماژول عمداً کوچک است: یک فایل Lua که یک جدول با یک نقطهٔ ورود برمی‌گرداند. سطح تست همان نقطهٔ ورود است؛ بقیه private است.

### `main.lua` — dispatch و گزارش

- `arg` را سخت‌گیرانه پارس می‌کند: اکشن ناشناخته و آپشن ناشناختهٔ `check`/`health` با کد ۱ خارج می‌شوند.
- `check` فایل `latest_benchmark.json` را اتمیک می‌نویسد، `best_*` را در UCI ذخیره می‌کند، فقط وقتی برندهٔ deep-test وجود دارد (و auto-apply روشن/درخواست‌شده است) اعمال می‌کند، و نمونهٔ health را **آخر** می‌گیرد تا کارت نودی را توصیف کند که هنگام خروج فعال است.
- `test-nodes`/`test-dns` دقیقاً مثل `check` از `direct_interface` (و `max_nodes_to_test`) خوانده می‌شوند.

### `json.lua` — یک encoder

خروجی ماژول: `encode(value)` و `write_file(path, value)`.

- کوتیشن، بک‌اسلش و همهٔ کاراکترهای کنترلی (`\u00XX`) را escape می‌کند. کپی‌های خصوصی قبلی اینجا اختلاف داشتند: نسخهٔ `main.lua` از `%q` استفاده می‌کرد که برای newline داخلی رشته `"\<newline>"` تولید می‌کرد — JSON نامعتبر که کل کارت داشبورد را خالی می‌کرد.
- `write_file` اول `path.tmp` می‌نویسد بعد rename می‌کند، پس LuCI هنگام poll هرگز فایل نیمه‌نوشته نمی‌خواند. جدول خالی به‌صورت `[]` انکود می‌شود؛ UI فیلد `errors` را بر همان اساس می‌خواند.

### `node_bench.lua`

`run({iface, max_candidates, quiet})` ← `{best_node, candidates, total_nodes, reachable_nodes}` (یا `nil, err`).

- فاز ۱: دو connect غیرمسدودکنندهٔ `nixio` متصل به `iface` ‏(`bindtodevice`) با poll ‏۱۵۰۰ms، میانگین RTT و جیتر `|Δ|`.
- ترتیب فاز ۲ برابر `tcp_rtt + cpu_penalty` است (همان جریمهٔ امتیازدهی) تا ترانسپورت‌های سبک قبل از grpc/xhttp/h3 تست عمیق شوند، به‌جای ترتیب صرف ping — در اشتراک‌های CDN همهٔ endpointها حدود ۱۱۵ تا ۱۲۵ms جواب می‌دهند و ping به‌تنهایی کل بودجهٔ تلاش را روی ترانسپورت‌های سنگین می‌سوزاند.
- فاز ۲: برای هر کاندید، `app.sh run_socks` روی پورت **یک‌تا به‌ازای هر پروسه** (`48950 + pid % 10000`) با flag یکتا (`url_test_<id>_<pid>`) بالا می‌آید، صبر می‌شود تا listener قبول کند (poll، حداکثر ~۳ ثانیه — `sleep 1` ثابت استارت‌های کند را اشتباه FAIL می‌کرد)، curl برای TTFB، بعد دقیقاً پروسه‌های همان flag کشته می‌شوند. پورت+flag یکتا همان چیزی است که اجرای هم‌زمان UI/cron/CLI را امن می‌کند: listener مشترکی نیست که نود اشتباه را اندازه بگیرد و kill متقاطع هم نیست.
- فیلتر ورودی: سکشن‌های نوع `nodes` با address/port/remarks، به‌جز placeholder به‌نام `examplenode` (با اسم سکشن یا remark از نوع `Example…`)، remarkهای اطلاعات ترافیک (سبک `…/1TB`) و نود shunt به‌نام `rulenode`. اسم‌های قانونی شامل «Front»/«Game» دیگر حذف نمی‌شوند.
- اگر هیچ نودی فاز ۲ را رد نکند، کاندیدها برای نمایش با وضعیت `TCP_ONLY` برمی‌گردند و `best_node` عمداً **nil** می‌ماند — نود تأییدنشده هرگز به‌عنوان پیشنهاد ذخیره یا auto-apply نمی‌شود.

### `dns_bench.lua`

`run({iface, allow_domestic_as_primary, quiet})` ← `{results, best_doh, best_tcp, best_udp, best_domestic, best_direct}`.

- UDP 53: کوئری خام A برای `example.com` و چک بایت‌های پاسخ برای `188.114.98.*`، `10.10.34.*`، `10.10.35.*` ← `POISONED`.
- TCP 53: handshake غیرمسدودکننده با poll ‏۸۰۰ms. ‏DoH 443: ‏`curl --interface <iface>`.
- شکست `io.popen` guard شده است (handle تهی قبلاً کل `check` را قبل از هر ذخیره‌سازی می‌خواباند).
- `best_direct` = بهترین UDP خارجی، وگرنه TCP، وگرنه DoH (داخلی فقط با opt-in). از این میان فقط برندهٔ UDP هرگز به‌عنوان DNS مستقیم *اعمال* می‌شود (بخش `apply.lua`)؛ بقیه advisory می‌مانند.

### `health.lua`

`run({json, quiet, failover})` ← `{code, verdict, rate, failover, payload}`؛ وقتی قفل دست دیگری است `{skipped=true, code=75}`.

نمونه‌گیری: `health_probe_count` درخواست HTTPS از داخل تونل زنده، با نقطهٔ شروع چرخان بر اساس طول تاریخچه تا پروب اضافه همیشه به یک endpoint نخورد. exit codeهای curl به `RESET`/`TLS_FAIL`/`TIMEOUT`/`DNS_FAIL`/… نگاشت می‌شوند و وقتی connect لوکال زیر ۱۰۰ms پذیرفته شده و TLS شروع نشده پسوند `_AT_PROXY` می‌گیرد.

حکم، به این ترتیب:

1. `rate >= health_min_success_pct` ← `HEALTHY` (اول چک می‌شود: نرخ بالا از داخل تونل از گیتوی ساکت در ICMP معتبرتر است)،
2. baseline پایین (`wan_up=false`: اینترفیس WAN پایین، یا هم گیتوی هم 1.1.1.1 روی ICMP ساکت‌اند) ← `LINK_DOWN`،
3. `rate >= health_degrade_pct` ← `DEGRADED`، وگرنه `BROKEN`.

اعداد UCI clamp می‌شوند (پروب ۲ تا ۱۲، درصدها مرتب، تاریخچه ۲۴ تا ۱۰۰۰۰). اهداف پروب باید URLهای `https://` بدون کاراکتر معنادار شلی باشند؛ هر چیز دیگری حذف و پیش‌فرض‌های داخلی استفاده می‌شوند.

قرنطینه بین‌سیکلی است: هدفی با صفر موفقیت در دو سیکل متوالی — در حالی که نرخ کلی ≥۶۰٪ و حداقل یک هدف دیگر کار می‌کند — برای ۳۰ دقیقه از چرخش خارج می‌شود. همیشه حداقل دو هدف در چرخش می‌مانند. (نسخهٔ اول پروب‌های داخل سیکل را می‌شمرد؛ با ۳ هدف و ۴ پروب، هدف وسط همیشه فقط یک پروب می‌گرفت، پس endpoint فیلترشدهٔ ثابت نرخ را برای همیشه روی ۷۵٪ قفل می‌کرد.)

Failover ‏(`--failover` + `health_auto_failover='1'` + ‏streak ≥ ‏`health_confirm_cycles` + خارج از cooldown): اولین نود در `latest_benchmark.json` که آبجکتش `status="OK"` دارد و هنوز در UCI پاس‌وال وجود دارد انتخاب می‌شود. اسکن، `id` و `status` را مستقل از هم از هر آبجکت بیرون می‌کشد — ترتیب `pairs()` در Lua پایدار نیست، پس regex قدیمی «id قبل از status» می‌توانست بدترین نود گزارش را برگرداند. Apply، نمونه‌برداری مجدد، و فقط وقتی نگه داشته می‌شود که نرخ جدید از آستانهٔ سالم رد شود؛ وگرنه اسنپ‌شات برمی‌گردد و cooldown سی‌دقیقه‌ای فعال می‌شود. `health.json` **بعد** از failover نوشته می‌شود (با نود جدید، نمونه‌ها و streak صفرشده)، پس کارت هرگز نودی را نشان نمی‌دهد که تازه از آن switch کرده‌ایم.

قفل: lock از نوع `mkdir` در `/var/run/pwsentinel/health.lock` با pid+token؛ هنگام release فقط وقتی حذف می‌شود که token هنوز مال ما باشد. رقیبی که هنوز pid ندیده یک ثانیه صبر می‌کند به‌جای اینکه lock تازه‌ساخته را بدزدد. نوشتن وضعیت‌ها (`health.json`، تاریخچه، streak، قرنطینه) از مسیر temp+rename اتمیک رد می‌شوند.

### `apply.lua`

`apply(node_id, doh_url, doh_ip, direct_dns)` ← `true, msg` / `false, msg`. ‏`direct_dns` از نوع `{ip=…, protocol="udp"}` است (رشتهٔ IPv4 ساده هم قبول می‌شود و UDP فرض می‌شود).

- قبل از دست‌زدن به چیزی اعتبارسنجی می‌کند: ‏node id با الگوی `^[%w_%-]+$`، URL مربوط به DoH از نوع `https://` بدون کوتیشن/فاصله، IP مستقیم IPv4 واقعی.
- اول اسنپ‌شات: ‏`/etc/config/passwall2` ← ‏`/etc/pwsentinel/backup_passwall2.uci` ‏(tmp+rename، ‏mode 600)، اسنپ‌شات قبلی به `.prev.uci` چرخیده و در مسیر قدیم `/var/run` هم mirror می‌شود. ماندگاری محل نکتهٔ اصلی است: ‏`/var/run` روی tmpfs است، پس بکاپ قدیمی با reboot پاک می‌شد در حالی که rollback هنوز به آن اشاره می‌کرد.
- `rulenode.default_node`، ‏`remote_dns_doh`/`remote_dns_protocol` و — فقط برای برندهٔ UDP تأییدشده — ‏`direct_dns`/`direct_dns_protocol` را ست می‌کند. ‏(`get_direct_dns` در `app.sh` پاس‌وال دقیقاً همین دو کلید را وقتی پروتکل `udp`/`tcp` باشد می‌خواند.)
- Restart، بعد تأیید تا وقتی **دو** پروب HTTPS موفق شوند یا ۲۵ ثانیه بگذرد. یک پروب روی مسیر با ۵۰٪ لاس یعنی سکه‌انداختن؛ fallback به HTTP ساده عمداً نیست، چون handshake خراب TLS را پنهان می‌کند.
- `restore_backup()` اسنپ‌شات را برمی‌گرداند (اول فایل ماندگار، بعد legacy) و restart می‌کند. `reload` در پاس‌وال یک restart کامل است؛ کد صریحاً `restart` صدا می‌زند.

### `failsafe.sh` + init script

دیده‌بان نرخ‌محور. lock از نوع `mkdir` مال خودش را می‌گیرد، وقتی pid بنچمارک/apply زنده است یا پاس‌وال از قبل خاموش است اجرا نمی‌شود، هر مقدار عددی UCI را اعتبارسنجی/clamp می‌کند و exit code مربوط به health را می‌خواند:

- `0` سالم ← کاری نمی‌کند. `75` ردشده ← کاری نمی‌کند (sampler مشغول نه شاهد سلامت است نه شاهد خرابی؛ کد قدیم آن را سالم حساب می‌کرد و چیزی را هم reset نمی‌کرد).
- `4` ‏`LINK_DOWN` ← فقط log؛ لینک LTE/WAN هرگز به گردن نود انداخته نمی‌شود.
- `2`/`3` با streak ≥ ‏`health_confirm_cycles` و `health_auto_failover='1'` ← ‏`health --failover` ‏(که دوباره تأیید می‌کند و می‌تواند rollback کند؛ ‏75 به‌عنوان «skip شده» گزارش می‌شود نه موفقیت).
- ‏streak ≥ ‏`failsafe_loss_threshold` و `failsafe_emergency_disable='1'` ← نوشتن `/etc/config/.pwsentinel_bypass`، غیرفعال‌کردن پاس‌وال، reload و مسلح‌کردن تایمر جداشده‌ای که بعد از `failsafe_recover_after` دقیقه پاس‌وال را دوباره روشن می‌کند. ‏`init.d/pwsentinel:start_service` در هر start marker را چک می‌کند (بازیابی حتی وقتی اپ خاموش است هم اجرا می‌شود) و آنجا پاس‌وال را دوباره فعال می‌کند، پس reboot داخل پنجرهٔ bypass نمی‌تواند روتر را برای همیشه بدون پراکسی بگذارد — حالت خرابی نسخهٔ قبلی که تنها بازیابی‌اش تایمری بود که با reboot می‌مرد.

init script فقط cron را نگه می‌دارد. `setup_cron` خطوطی را که `/usr/bin/pwsentinel` را صدا می‌زنند حذف می‌کند (نه هر خطی که صرفاً این کلمه را دارد)، خط بنچمارک (`check_interval`) و خط دیده‌بان (`failsafe_check_interval`) را می‌نویسد و cron را **از جمله وقتی app خاموش است** reload می‌کند — وگرنه خاموش‌کردن اپ در LuCI یک بنچمارک زمان‌بندی‌شده را در حال اجرا رها می‌کرد. مقادیر بازهٔ ناشناخته با یک خط لاگ به پیش‌فرض برمی‌گردند.

### ماژول‌های مشترک: ‏`state`، ‏`net`، ‏`defaults`، ‏`config_migrate`

- ‏`state.lua` مالک همهٔ مسیرهای زیر ‏`/var/run/pwsentinel/` و ‏`/etc/pwsentinel/` است، به‌همراه نوشتن اتمیک متن (فایل موقت + rename). ماژول‌های ‏`main`، ‏`health` و ‏`apply` ثابت‌ها و helperهایشان را از همین‌جا می‌گیرند به‌جای اینکه دوباره تعریفشان کنند.
- ‏`net.lua` مالک پروب‌هاست: ‏`probe_tcp_once` (که هم فاز ۱ در ‏`node_bench` و هم چک ‏TCP 53 در ‏`dns_bench` از آن استفاده می‌کنند)، ‏`curl_fields` (فیلدهای تایمینگ برای سمپلر health) و ‏`classify_curl` (نگاشت exit code مربوط به curl به برچسب خطا). ‏`nixio` به‌صورت lazy داخل خود پروب require می‌شود تا classifier خالص بدون OpenWrt تست واحد داشته باشد.
- ‏`defaults.lua` تنها منبع حقیقت پیش‌فرض‌های UCI است. fallbackهای Lua از همین جدول خوانده می‌شوند، installer کلیدهای غایب UCI را از همین پر می‌کند (‏`config_migrate.merge`) و ‏`scripts/check.sh` اگر فایل UCI shipped، پیش‌فرض‌های فرم LuCI یا literalهای fallback در ‏`failsafe.sh` از آن منحرف شده باشند fail می‌شود.
- ‏`config_migrate.lua` یک کرسر UCI می‌گیرد (پس با یک کرسر جعلی قابل تست است): ‏`merge` کلیدهای غایب را اضافه می‌کند بدون دست‌زدن به مقادیر موجود، و ‏`prune_dead` آپشن‌های ‏`test_direct_dns`/`top_dns_count`/`bypass_mark` را حذف می‌کند. installer قبل از اجرایش از کانفیگ فعلی در ‏`/etc/pwsentinel/config-backup-<timestamp>.uci` بکاپ می‌گیرد و قبل از کپی هر چیزی، سینتکس همهٔ فایل‌های Lua/shell shipped را با preflight چک می‌کند.

## مدل async رابط LuCI

دو محدودیت سخت UI را شکل می‌دهند: ‏`uhttpd` بعد از ۶۰ ثانیه CGI را می‌کشد (`script_timeout`) و `rpcd` تا ۳۰ ثانیه منتظر بسته‌شدن پایپ‌های فرزند می‌ماند (`UBUS_STATUS_TIMEOUT`).

پس هر کار طولانی (بنچمارک، health، apply، rollback) از یک لانچر `start-*` رد می‌شود که فوراً `OK` برمی‌گرداند:

```text
browser ──fs.exec──▶ pwsentinel start-bench ──▶ OK (~30 ms)
                        └─ (lua main.lua check …) </dev/null >/dev/null 2>&1 &
                           pid → /var/run/pwsentinel/benchmark.pid
browser ──fs.read──▶ benchmark.log   (هر ۱ ثانیه، داخل مودال)
browser ──fs.exec──▶ bench-status    (جایگزین: RUNNING / IDLE)
```

زیرشل هر سه استریم استاندارد را می‌بندد، `main.lua` بافر stdout را خاموش می‌کند (`setvbuf("no")`) و پایان کار با مارکر `=== __*_COMPLETE__ ===` یا fallback وضعیت تشخیص داده می‌شود. کارت کیفیت علاوه بر این هر ۳۰ ثانیه `health.json` را poll و وقتی timestamp عوض شد همانجا re-render می‌کند (interval با خروج ویو از DOM پاک می‌شود).

## فایل‌های وضعیت و JSON

وضعیت زمان اجرا در `/var/run/pwsentinel/` ‏(tmpfs): ‏`latest_benchmark.json`، ‏`health.json`، ‏`health_history.tsv`، ‏`health_streak`، ‏`health_quarantine`، ‏`health_cooldown`، لاگ/pid جاب‌های `benchmark|apply|health|rollback` و `failsafe_triggered`. ماندگارها: ‏`/etc/pwsentinel/backup_passwall2.uci{,.prev.uci}` و `/etc/config/.pwsentinel_bypass`.

`latest_benchmark.json`:

```json
{
  "timestamp": "2026-12-11 07:38:00",
  "total_nodes": 109, "reachable_nodes": 108,
  "best_node": { "id": "C5WG5tHp", "remarks": "…", "protocol": "vless", "transport": "ws",
                 "tcp_rtt": 119.1, "jitter": 8.2, "ttfb": 1213.6, "score": 646.6, "status": "OK" },
  "best_doh": { "name": "Cloudflare (1.1.1.1)", "ip": "1.1.1.1", "doh": "https://1.1.1.1/dns-query",
                "doh_time": 589.7, "doh_status": "OK" },
  "best_tcp": { }, "best_udp": { }, "best_direct": { }, "best_domestic": { },
  "nodes": [ ], "dns": [ ]
}
```

`health.json`:

```json
{
  "timestamp": "…", "node": { "id": "…", "name": "…" },
  "probe_count": 6, "success": 5, "success_rate": 83, "verdict": "HEALTHY",
  "consecutive_failures": 0, "thresholds": { "healthy": 80, "degraded": 50 },
  "link": { "wan_up": true, "wan_state": "up", "gateway": "192.168.0.1",
            "gateway_ok": true, "inet_ok": true },
  "errors": { "TLS_FAIL_AT_PROXY": 1 },
  "samples": [ { "url": "…", "code": "204", "connect_ms": 5, "tls_ms": 1063,
                 "total_ms": 1258, "rc": 0, "state": "OK", "ok": true } ],
  "history": [ { "time": "…", "ok": 5, "total": 6, "rate": 83,
                 "verdict": "HEALTHY", "node": "…" } ],
  "failover": { "from": "…", "to": "…", "rate_after": 100 }
}
```

وقتی تلاشی انجام شده ولی نگه داشته نشده، به‌جای آن `failover_attempt` (با `applied`/`rolled_back`) می‌آید.

## ACL

فایل `luci-app-pwsentinel.json` دسترسی خواندن روی UCIهای `pwsentinel` و `passwall2` و فقط فایل‌های مشخصی از وضعیت که صفحه می‌خواند (JSON بنچمارک/health و چهار لاگ جاب، زیر هر دو مسیر `/var/run` و `/tmp/run`) و exec روی `/usr/bin/pwsentinel*` می‌دهد. دسترسی نوشتن فقط UCI مربوط به `pwsentinel` را پوشش می‌دهد — صفحه هرگز UCI پاس‌وال را نمی‌نویسد (اسکریپت‌های سمت root این کار را می‌کنند) و `backup_passwall2.uci` عمداً از طریق ACL خواندنی نیست.
