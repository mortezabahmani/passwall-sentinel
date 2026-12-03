# معماری فنی و راهنمای توسعه‌دهندگان PassWall Sentinel

این مستند جزئیات دقیق فنی ماژول‌ها، نحوه اتصال به ساختارهای OpenWrt، مدل ارتباط غیرهمگام (Async IPC) بین رابط وب و روتر، و ساختار فایل‌های زمان اجرا را تشریح می‌کند.

---

## ۱. نقشه فایل‌ها در مخزن و روتر

| مسیر در مخزن گیت | مسیر نصب روی OpenWrt | نقش و وظیفه |
| :--- | :--- | :--- |
| [`files/usr/bin/pwsentinel`](../files/usr/bin/pwsentinel) | `/usr/bin/pwsentinel` | اسکریپت اصلی CLI و راه‌انداز جاب‌های پس‌زمینه (`start-bench`, `start-apply`) |
| [`files/usr/share/pwsentinel/main.lua`](../files/usr/share/pwsentinel/main.lua) | `/usr/share/pwsentinel/main.lua` | هسته مرکزی Lua برای هماهنگی بنچمارک‌ها، ساخت JSON و ثبت در UCI |
| [`files/usr/share/pwsentinel/node_bench.lua`](../files/usr/share/pwsentinel/node_bench.lua) | `/usr/share/pwsentinel/node_bench.lua` | موتور بنچمارک دوفازی نودهای PassWall 2 (تست TCP/Jitter + تست عمیق SOCKS5) |
| [`files/usr/share/pwsentinel/dns_bench.lua`](../files/usr/share/pwsentinel/dns_bench.lua) | `/usr/share/pwsentinel/dns_bench.lua` | ممیزی مستقیم ۵۰ DNS (تشخیص مسمومیت UDP 53، تست TCP 53 و DoH 443) |
| [`files/usr/share/pwsentinel/dns_list.lua`](../files/usr/share/pwsentinel/dns_list.lua) | `/usr/share/pwsentinel/dns_list.lua` | جدول ۴۰ ارائه‌دهنده بین‌المللی و ۱۰ سامانه داخلی ایران |
| [`files/usr/share/pwsentinel/apply.lua`](../files/usr/share/pwsentinel/apply.lua) | `/usr/share/pwsentinel/apply.lua` | پشتیبان‌گیری اتمیک، اعمال تنظیمات، ریستارت PassWall 2، تست ۲۵ ثانیه‌ای و رول‌بک |
| [`files/usr/share/pwsentinel/failsafe.sh`](../files/usr/share/pwsentinel/failsafe.sh) | `/usr/share/pwsentinel/failsafe.sh` | دیده‌بان کرون با قابلیت سوئیچ پیش‌دستانه در خطای دوم و بای‌پس اضطراری در آستانه سوم |
| [`files/etc/config/pwsentinel`](../files/etc/config/pwsentinel) | `/etc/config/pwsentinel` | فایل پیکربندی UCI و ذخیره آخرین نتایج برنده |
| [`files/etc/init.d/pwsentinel`](../files/etc/init.d/pwsentinel) | `/etc/init.d/pwsentinel` | ثبت زمان‌بندی در `/etc/crontabs/root` و تریگر تغییرات UCI |
| [`files/usr/share/luci/menu.d/luci-app-pwsentinel.json`](../files/usr/share/luci/menu.d/luci-app-pwsentinel.json) | `/usr/share/luci/menu.d/luci-app-pwsentinel.json` | افزودن آیتم منوی `Services -> PassWall Sentinel` (`order: 55`) |
| [`files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json`](../files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json) | `/usr/share/rpcd/acl.d/luci-app-pwsentinel.json` | سطح دسترسی‌های RPCD و UBUS برای خواندن/نوشتن UCI و فایل‌ها و اجرای دستورات |
| [`files/www/luci-static/resources/view/pwsentinel/overview.js`](../files/www/luci-static/resources/view/pwsentinel/overview.js) | `/www/luci-static/resources/view/pwsentinel/overview.js` | رابط کاربری LuCI JS (`view.extend`) شامل کارت‌های وضعیت، جداول و پنجره‌های لاگ زنده |

---

## ۲. مدل اجرای غیرهمگام (Async Web UI & RPCD)

در OpenWrt اجرای همگام دستورات طولانی تحت وب با دو محدودیت سخت‌افزاری/نرم‌افزاری مواجه می‌شود:
۱. **محدودیت ۶۰ ثانیه‌ای `uhttpd` (`script_timeout`):** درخواست‌های CGI طولانی‌تر از ۶۰ ثانیه قطع شده و در مرورگر خطای `XHR request aborted by browser` می‌دهند.  
۲. **محدودیت ۳۰ ثانیه‌ای لوله `rpcd`:** در فراخوانی `ubus call file exec`، سرویس `rpcd` تا بسته شدن فایل دیسکریپتورهای `stdout` و `stderr` منتظر می‌ماند. اگر زیرفرآیند پس‌زمینه لوله را نبندد، پس از ۳۰ ثانیه خطای `UBUS_STATUS_TIMEOUT` (کد `7`) رخ می‌دهد.

### معماری حل مشکل در Sentinel
هر دو دکمه **Run Benchmark Now** (`start-bench`) و **Apply Recommendation** (`start-apply`) از الگوی زیر استفاده می‌کنند:
1. جاوااسکریپت با `fs.exec('/usr/bin/pwsentinel', ['start-bench'])` درخواست را از طریق UBUS می‌فرستد.
2. شل با بستن کامل ورودی و خروجی استاندارد زیرفرآیند (`</dev/null >/dev/null 2>&1 &`)، پردازش پس‌زمینه را کاملاً جدا می‌کند، PID را بیرون زیرشل (`$!`) در `/var/run/pwsentinel/*.pid` می‌نویسد و در ~۳۰ میلی‌ثانیه رشته `OK` را برمی‌گرداند.
3. ماژول `main.lua` با دستور `io.stdout:setvbuf("no")` بافرینگ خروجی را خاموش می‌کند تا لاگ‌ها لحظه‌به‌لحظه روی فایل نوشته شوند.
4. مرورگر هر ۱ ثانیه فایل لاگ را با `fs.read()` می‌خواند و در مودال نمایش می‌دهد تا به مارکر پایان (`=== __BENCHMARK_COMPLETE__ ===` یا `=== __APPLY_COMPLETE__ ===`) برسد (همراه با چک جایگزین `bench-status` / `apply-status` هر ۵ ثانیه).

---

## ۳. مدل دسترسی RPCD و خواندن وضعیت UCI

در [`overview.js`](../files/www/luci-static/resources/view/pwsentinel/overview.js):
* مقادیر تنظیمات (`passwall2` و `pwsentinel`) مستقیماً از طریق API رسمی `uci.load()` و `uci.get()` خوانده می‌شوند (نه با `fs.read('/etc/config/...')` که توسط RPCD مسدود است).
* فایل `latest_benchmark.json` و لاگ‌ها ابتدا از `/var/run/pwsentinel/` و در صورت نیاز با فال‌بک از `/tmp/run/pwsentinel/` خوانده می‌شوند (زیرا در OpenWrt مسیر `/var/run` لینک به `/tmp/run` است).
* فایل ACL ([`luci-app-pwsentinel.json`](../files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json)) دسترسی‌های زیر را تعریف می‌کند:
  - `read`: مجوز `cgi-io: ["exec"]`، `uci: ["pwsentinel", "passwall2"]`، `ubus.file: ["read", "exec"]`، `ubus.uci: ["get"]` و مجوز مسیرهای `/var/run/pwsentinel/*`، `/tmp/run/pwsentinel/*` و `/usr/bin/pwsentinel*`.
  - `write`: افزودن مجوز نوشتن در مسیرهای state، اجرای `/etc/init.d/pwsentinel*` و `ubus.uci: ["get", "set", "commit"]`.

---

## ۴. جزئیات بنچمارک نودها (`node_bench.lua`)

* **بارگذاری و فیلتر نودها:** تمام سکشن‌های `nodes` در `/etc/config/passwall2` که `address`، `port` و `remarks` دارند خوانده شده و عناوین کنترلی (`rulenode`, `Example`, `Front`, `Game`, `1TB`) کنار گذاشته می‌شوند.
* **فاز ۱ (پینگ TCP و Jitter):** تابع `test_tcp_and_jitter` دو بار با تایم‌اوت `1500ms` و سوکت غیرمسدودکننده `nixio` متصل‌شده به اینترفیس `direct_interface` (`bindtodevice`) تست می‌گیرد، میانگین RTT و جیتر (`|rtt2 - rtt1|`) را حساب کرده و نودهای دسترس‌پذیر را مرتب می‌کند.
* **فاز ۲ (تست عمیق SOCKS5):** تا سقف `target_working * 6` (در تنظیم پیش‌فرض تا ۳۰ نود برای رسیدن به ۵ نود سالم)، با `NO_REC_PROCESS=1 /usr/share/passwall2/app.sh run_socks` یک پراکسی موقت روی `127.0.0.1:48950` بالا می‌آورد، پس از ۱ ثانیه با `curl --connect-timeout 3 --max-time 5 -x socks5h://127.0.0.1:48950` به `http://www.apple.com/library/test/success.html` (یا فال‌بک `https://www.google.com/generate_204`) درخواست می‌زند، امتیاز ترکیبی را محاسبه کرده و فرآیند موقت را با `pgrep` پاک می‌کند.
* **فال‌بک `TCP_ONLY`:** اگر هیچ نودی تست HTTP/HTTPS را پاس نکند، ۵ نود برتر فاز ۱ با وضعیت `TCP_ONLY` در جدول ذخیره می‌شوند.

---

## ۵. جزئیات ممیزی ۵۰ دی‌ان‌اس (`dns_bench.lua`)

* **UDP 53:** بسته باینری استاندارد DNS (A رکورد `example.com`) با سوکت `dgram` متصل به `iface` (تایم‌اوت ۲ ثانیه) ارسال می‌شود. پاسخ دریافتی از نظر حضور پیشوندهای آی‌پی جعلی فیلترینگ (`188.114.98.*`، `10.10.34.*`، `10.10.35.*`) بررسی و در صورت تطابق `POISONED` ثبت می‌گردد.
* **TCP 53:** تست غیرمسدودکننده اتصال TCP به پورت ۵۳ با `nixio.poll(..., 800)` میلی‌ثانیه.
* **DoH 443:** اجرای `curl --interface <iface> --connect-timeout 1 --max-time 1.5` با کوئری DNS-over-HTTPS روی پورت ۴۴۳.
* **دسته‌بندی برنده‌ها:** `best_doh`، `best_tcp` و `best_udp` فقط از سرورهای سالمِ بخش `foreign` انتخاب می‌شوند و `best_domestic` صرفاً در بخش مرجع نمایش داده می‌شود (مگر اینکه کاربر `use_domestic_as_primary` را `'1'` بگذارد).

---

## ۶. فایل‌های وضعیت زمان اجرا (`/var/run/pwsentinel/`)

| نام فایل | کاربرد |
| :--- | :--- |
| `latest_benchmark.json` | خروجی کامل JSON شامل آمار نودها، ۵۰ DNS و برندگان هر دسته جهت نمایش در داشبورد |
| `benchmark.log` / `benchmark.pid` | خروجی زنده بنچمارک و شناسه پردازش پس‌زمینه |
| `apply.log` / `apply.pid` | خروجی زنده عملیات Apply و شناسه پردازش پس‌زمینه |
| `backup_passwall2.uci` | اسنپ‌شات پشتیبان از `/etc/config/passwall2` پیش از هر تغییر |
| `failsafe_count` | شمارنده خطاهای متوالی ثبت‌شده توسط `failsafe.sh` |
| `failsafe_triggered` | فایل نشانگر زمان فعال‌سازی بای‌پس اضطراری |

---

## ۷. زمان‌بندی Cron و مکانیزم ضد بریک (`init.d` + `failsafe.sh`)

* سرویس `/etc/init.d/pwsentinel` فقط وظیفه ثبت ردیف‌های کرون در `/etc/crontabs/root` را بر عهده دارد (تست دوره‌ای طبق `check_interval` + اجرای `failsafe` هر ۲ دقیقه). حلقه تکراری procd حذف شده است تا تداخل و Race Condition روی `failsafe_count` رخ ندهد.
* اسکریپت `failsafe.sh` پس از شکست در هر دو تست `google.com/generate_204` و `apple.com/library/test/success.html` شمارنده را بالا می‌برد:
  - در خطای **شماره ۲** به صورت پیش‌دستانه `pwsentinel check --auto` را اجرا می‌کند تا نود سالم جایگزین شود.
  - در صورت رسیدن به آستانه `failsafe_loss_threshold` (پیش‌فرض ۳)، PassWall 2 را موقتاً غیرفعال کرده و اتصال مستقیم WAN را آزاد می‌کند تا دسترسی مدیریت روتر محفوظ بماند.
