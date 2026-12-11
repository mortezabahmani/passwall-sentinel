# عیب‌یابی

اول نشانه، بعد چکی که ثابت می‌کند، بعد راه‌حل.

## خطای `Benchmark failed: Permission denied` (یا apply/rollback)

**چک:** مطمئن شوید ACL واقعاً نسخهٔ shipped است و rpcd reload شده:

```sh
sed -n 1,5p /usr/share/rpcd/acl.d/luci-app-pwsentinel.json
/etc/init.d/rpcd restart
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/
```

**علت:** در OpenWrt جدید، یک بلاک `"exec"` در سطح بالای فایل ACL نادیده گرفته می‌شود. مجوزها باید زیر `read`/`write` با ساختار `"cgi-io": ["exec"]`، ‏`"file": { "/path": ["exec"] }` و `ubus` باشند. ACL shipped دقیقاً فایل‌های وضعیت خوانده‌شده توسط صفحه و exec روی `/usr/bin/pwsentinel*` را می‌دهد.

## `XHR request aborted by browser` بعد از حدود ۳۰ تا ۶۰ ثانیه

**علت:** فراخوانی همگام CGI/RPC به `script_timeout` شصت‌ثانیه‌ای `uhttpd` یا انتظار ۳۰ثانیه‌ای پایپ در rpcd خورده است. بنچمارک کامل ۹۰ تا ۱۲۰ ثانیه طول می‌کشد و restart پاس‌وال حدود ۴۰ ثانیه؛ پس باید detached اجرا شوند.

**راه‌حل/چک:** از بیلد جدید استفاده کنید — LuCI ‏`start-bench`/`start-health`/`start-apply`/`start-rollback` را از طریق `fs.exec` صدا می‌زند (در ~۳۰ms برمی‌گردد) و فایل لاگ را poll می‌کند. روی روتر بررسی کنید:

```sh
pwsentinel start-bench    # فوری OK چاپ می‌کند
pwsentinel bench-status   # در حال کار RUNNING، در پایان IDLE
```

اگر این خطا مشخصاً روی rollback دیده می‌شود، روی بیلد قبل از 1.1.1 هستید: rollback از 1.1.1 پس‌زمینه‌ای است.

## کارت‌ها `Pending First Check` / `Unknown` نشان می‌دهند، یا درصد کیفیت کهنه به نظر می‌رسد

**چک‌ها:**

```sh
ubus call uci get '{"config": "pwsentinel", "section": "main", "option": "best_node_name"}'
ls -l /var/run/pwsentinel/latest_benchmark.json /var/run/pwsentinel/health.json
```

**علت‌ها، به ترتیب احتمال:**

1. **کش مرورگر.** قالب‌هایی مثل Proton2025 جاوااسکریپت را بر اساس timestamp پکیج کش می‌کنند. Hard-refresh بزنید (Ctrl+F5 / Cmd+Shift+R)، یا روی روتر: ‏`touch /lib/apk/db/installed` (بیلد apk) / ‏`touch /usr/lib/opkg/status` (opkg)، پاک‌کردن `/tmp/luci-*cache` و restart ‏rpcd.
2. **کارت کیفیت نمونهٔ قدیمی را نشان می‌دهد.** هدر کارت می‌گوید نمونه روی کدام نود گرفته شده (`sampled on …`). اگر همچنین نوشته *not the active node*، نمونه قبل از آخرین apply شماست — دکمهٔ **🩺 Health Check** را بزنید. از 1.1.1 خود apply نمونه را تازه می‌کند و کارت هم هر ۳۰ ثانیه `health.json` را poll می‌کند، پس درصد گیرکرده بعد از apply نباید رخ دهد.
3. **RPCD یک خواندن را مسدود کرده است.** کانفیگ باید با `uci.load()` لود شود، نه `fs.read('/etc/config/…')`، و ACL باید grantهای `ubus.uci` را داشته باشد.

## درصد health روی یک عدد ثابت گیر کرده (مثلاً همیشه ۷۵٪)

**ببینید نمونه‌ها واقعاً چه‌اند:**

```sh
pwsentinel health
tail -5 /var/run/pwsentinel/health_history.tsv
cat /var/run/pwsentinel/health_quarantine
```

**علت‌ها:**

- **پروب کم.** با ۴ پروب نرخ‌ها فقط 0/25/50/75/100 ممکن‌اند و با ۳ هدف، هدف وسط همیشه دقیقاً یک پروب می‌گرفت — endpoint فیلترشده (مثلاً ریست TLS روی `google.com/generate_204`) نرخ را برای همیشه روی ۷۵٪ قفل می‌کرد. پیش‌فرض‌ها حالا ۶ پروب با نقطهٔ شروع چرخان‌اند و چنین هدفی به‌ازای هر سیکل شکست‌خورده strike می‌گیرد (بعد از دو سیکل ۳۰ دقیقه قرنطینه).
- **نرخ واقعی است.** همان URL را از داخل تونل دستی دوازده بار بزنید. اگر `ok=7 fail=5` گرفتید، نود واقعاً حدود ۴۰٪ اتصال‌های جدید را می‌اندازد و ۶۰–۷۵٪ عدد صادقانه‌ای است. switch بین نودهای روی یک upstream خراب آن را تکان نمی‌دهد.
- **همهٔ کاندیدها یک خانوادهٔ CDN هستند.** فاز ۱ لبهٔ CDN را اندازه می‌گیرد، پس ۵ نود اول می‌توانند یکسان به نظر برسند در حالی که همه در فاز ۲/health می‌افتند. `max_nodes_to_test` را بالا ببرید (مثلاً ۱۰) تا نود غیرCDN اشتراک هم تست عمیق شود.

## `LINK_DOWN` یا `BROKEN` — کدام است؟

`pwsentinel health` خط baseline را چاپ می‌کند (`wan_up`، گیتوی، inet). قبل از عوض‌کردن نود آن را بخوانید:

- `LINK_DOWN`: اینترفیس WAN پایین است، یا هم گیتوی هم 1.1.1.1 روی ICMP ساکت‌اند، **و** پروب‌ها شکست خورده‌اند. این سمت LTE/ISP است. restart نودها کمکی نمی‌کند؛ اول مودم/سیگنال را چک کنید.
- `BROKEN`/`DEGRADED` با `wan_up=true`: لینک مستقیم خوب است و لاس روی مسیر پراکسی است. قلمرو failover (اگر روشن باشد).
- گیتوی ساکت به‌تنهایی دیگر `LINK_DOWN` تولید نمی‌کند: اگر پروب‌ها به نرخ آستانهٔ سالم برسند حکم `HEALTHY` است، چون ترافیک عبوری از تونل از یک ping مهم‌تر است. بعضی CPEها اصلاً به ping جواب نمی‌دهند.

## خروج health با ۷۵ و پیام «اجرای دیگری در حال کار است»

Exit 75 یعنی قفل sampler دست دیگری بوده — سیکل cron هم‌زمان، یک Health Check دستی در UI، نمونهٔ بعد از apply، یا نمونهٔ انتهایی یک `check`. عمداً سالم حساب نمی‌شود (دیده‌بان log می‌کند و کاری نمی‌کند). اگر مدام رخ می‌دهد، چیزی دارد نمونه‌گیری را دوباره تریگر می‌کند: `crontab -l` را برای خطوط تکراری چک کنید؛ هم‌پوشانی دیده‌بان با یک Health Check دستی عادی و بی‌خطر است.

## جدول‌ها خالی‌اند یا بعد از بنچمارک «No healthy nodes found» می‌بینید

- فاز ۲ بعد از `max_nodes_to_test × 6` کاندید رها می‌کند. در فیلترینگ سنگین ممکن است کاندیدهای اول بر اساس ping همه در تست عمیق بیفتند. بیلدهای جدید تا ۳۰ نود (پیش‌فرض) تست می‌کنند و در بدترین حالت ردیف‌های `TCP_ONLY` را نشان می‌دهند — اما بدون برندهٔ deep-test، ‏`best_node` عمداً خالی است و **چیزی اعمال نمی‌شود**. `max_nodes_to_test` را بالا برید، یا بررسی کنید آیا نودهای اشتراک اصلاً از سمت WAN دسترس‌پذیرند (`pwsentinel test-nodes` خروجی فاز ۱ را نشان می‌دهد).
- اگر جدول‌ها بعد از یک اجرای موفق در مودال خالی‌اند، صفحه نتوانسته `latest_benchmark.json` را بخواند — مورد ACL/کش بالا را ببینید و از grantهای `/var/run/pwsentinel/*` (هر دو مسیر `/var/run` و `/tmp/run` در ACL فهرست شده‌اند) مطمئن شوید.

## DoH خارجی روی WAN مستقیم `ERR_000` می‌دهد

روی شبکه‌های فیلترشده عادی است: ممیزی DNS ‏`curl` را روی اینترفیس خام WAN اجرا می‌کند و DPI ‏TLS به hostnameهای معروف DoH ‏(`dns.google`، ‏`dns.quad9.net` و…) را ریست/دراپ می‌کند. سنتینل هر DoH سالمی را که مستقیماً جواب بدهد انتخاب می‌کند (`best_doh`)؛ endpointهای IPپایه مثل `https://1.1.1.1/dns-query` اغلب سالم می‌مانند. `ERR_000` در ممیزی *مستقیم* دربارهٔ آن ریزالور از داخل تونل چیزی نمی‌گوید.

## Apply می‌گوید تأیید شکست خورد و rollback کرد

`apply.log` را قدم‌به‌قدم بخوانید. علت‌های معمول:

- نود جدید از این روتر واقعاً مرده است (برندهٔ فاز ۲، اما تونل کامل با DoH جدید در ۲۵ ثانیه + 4 ثانیه warmup بالا نمی‌آید). اسنپ‌شات خودکار برمی‌گردد؛ کاندید بعدی را انتخاب کنید یا بنچمارک را دوباره بگیرید.
- `Failed to create safety backup` — ‏`/etc/pwsentinel/` قابل نوشتن نیست (در نصب عادی نباید رخ دهد؛ پوشهٔ اسنپ‌شات را `install.sh`/`apply.lua` می‌سازند).
- DNS مستقیم فقط وقتی نوشته می‌شود که برنده چک poison روی UDP را رد کرده باشد (`best_direct_dns_protocol='udp'`). برندهٔ مستقیم TCP-only/DoH-only عمداً advisory می‌ماند و skip می‌شود.

## Failsafe پاس‌وال را bypass کرده (پراکسی خاموش، اینترنت مستقیم وصل است)

فقط وقتی رخ می‌دهد که opt-in کرده باشید (`failsafe_emergency_disable='1'`). بازیابی دوبار خودکار است: تایمری بعد از `failsafe_recover_after` دقیقه پاس‌وال را دوباره روشن می‌کند و marker ماندگار `/etc/config/.pwsentinel_bypass` باعث می‌شود init script در start بعدی (از جمله بعد از reboot) آن را روشن کند. برای پایان‌دادن فوری:

```sh
uci set passwall2.@global[0].enabled='1' && uci commit passwall2
/etc/init.d/passwall2 reload
rm -f /etc/config/.pwsentinel_bypass
```

اگر مدام رخ می‌دهد، تونل واقعاً در آستانه‌ای که گذاشته‌اید خراب است — قبل از بالا بردن آستانه‌ها `logread | grep pwsentinel` و تاریخچهٔ health را بخوانید.

## Rollback می‌گوید اسنپ‌شاتی پیدا نشد

اسنپ‌شات‌ها در `/etc/pwsentinel/backup_passwall2.uci` هستند (نسل قبلی: `.prev.uci`)؛ بیلدهای قبل از 1.1.1 تنها کپی را در `/var/run` ‏(tmpfs) نگه می‌داشتند، پس بعد از reboot اصلاً وجود نداشت. `restore_backup()` اگر باشد به مسیر legacy هم برمی‌گردد. اگر هیچ‌کدام نباشند چیزی برای برگرداندن نیست — آخرین `apply` قبل از reboot همان کانفیگی است که روی آن هستید؛ یک بنچمارک تازه بگیرید تا پیشنهاد جدیدی داشته باشید. توجه کنید rollback فقط از آخرین اسنپ‌شات استفاده می‌کند؛ `.prev.uci` یک راه دستیِ «آخرین پناه» است (`cp /etc/pwsentinel/backup_passwall2.prev.uci /etc/config/passwall2`).

## در اسکریپت‌ها SSH ‏`Permission denied` می‌دهد

این محدودسازی سرعت اتصال در Dropbear است، نه بد بودن credentialها. دستورها را در یک سشن بچ کنید یا چند ثانیه فاصله بیندازید.

---

## Installer در Preflight متوقف می‌شود، یا `./files not found`

**نشانه‌ها:** ‏`Lua syntax error in ... - aborting, nothing was installed`، ‏`lua not found`، ‏`uci not found`، ‏`curl is required`، یا شکست smoke test ‏(`Installed binary does not run`) درست بعد از کپی.

**معنی:** preflight *قبل* از کپی هر چیزی اجرا می‌شود، پس شکست سینتکس نصب قبلی را دست‌نخورده می‌گذارد — فایل را درست کنید و دوباره اجرا کنید. ‏`./files not found` یعنی `install.sh` را بیرون از درخت استخراج‌شده اجرا کرده‌اید (یک اسکریپت تکیِ دانلودشده installer نیست)؛ آن را از داخل یک clone یا یک tarball ریلیز اجرا کنید.

**چک‌ها روی روتر:**

```sh
lua -v; command -v lua uci curl
uci -q get pwsentinel.main.enabled
ls /etc/pwsentinel/config-backup-*.uci   # بکاپ installer از کانفیگ قبلی
```

تنها وابستگی‌ای که installer خودش تلاش می‌کند نصب کند ‏`curl` است (`apk add curl` / ‏`opkg install curl`)؛ اگر چون روتر هنوز route ندارد شکست بخورد، دستی نصبش کنید و دوباره اجرا کنید. برگرداندن UCI قبلی pwsentinel یعنی کپی‌کردن جدیدترین ‏`config-backup-*.uci` به `/etc/config/pwsentinel`.
