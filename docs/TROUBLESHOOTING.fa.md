# راهنمای عیب‌یابی PassWall Sentinel

این راهنما تمام خطاهای واقعی مشاهده‌شده در محیط OpenWrt، LuCI و شبکه ایران به همراه علت دقیق و روش رفع آن‌ها را توضیح می‌دهد.

---

## ۱. خطای `Benchmark failed: Permission denied`

### نشانه
با کلیک روی **`⚡ Run Benchmark Now`** یا دکمه‌های دیگر، بلافاصله پیام خطای `Permission denied` ظاهر می‌شود.

### علت
در نسخه‌های جدید OpenWrt (`rpcd` + `cgi-io`)، کلید `"exec"` در سطح بالای فایل ACL پشتیبانی نمی‌شود. مجوز اجرا باید حتماً زیر شاخه `"read"` / `"write"` با ساختار `"cgi-io": ["exec"]` و `"file": { "...": ["exec"] }` ثبت شود.

### راه‌حل
اطمینان حاصل کنید آخرین فایل [`luci-app-pwsentinel.json`](../files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json) کپی شده باشد و سرویس را ریلود کنید:
```sh
/etc/init.d/rpcd restart
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/
```

---

## ۲. خطای `XHR request aborted by browser` در زمان تست یا Apply

### نشانه
اسپینر پس از حدود ۳۰ یا ۶۰ ثانیه متوقف شده و مرورگر خطای `XHR request aborted by browser` نمایش می‌دهد.

### علت
۱. وب‌سرور `uhttpd` دارای محدودیت زمانی ۶۰ ثانیه‌ای (`script_timeout`) برای درخواست‌های CGI است، در حالی که بنچمارک ۱۷۰+ نود و ۵۰ DNS حدود ۹۰ تا ۱۲۰ ثانیه زمان می‌برد.  
۲. سرویس `rpcd` هنگام اجرای دستور اگر زیرفرآیند پس‌زمینه ورودی/خروجی استاندارد را نبندد، پس از ۳۰ ثانیه تایم‌اوت (`UBUS_STATUS_TIMEOUT` کد ۷) می‌دهد.  
۳. دستور ری‌لود PassWall 2 در عمل سرویس را کامل ریستارت می‌کند (~۳۹ ثانیه) و سوکت‌های شبکه را ریست می‌کند.

### راه‌حل
از نسخه جدید اسکریپت‌های [`pwsentinel`](../files/usr/bin/pwsentinel) (دستورات غیرهمگام `start-bench` و `start-apply` با `</dev/null >/dev/null 2>&1 &`) و [`overview.js`](../files/www/luci-static/resources/view/pwsentinel/overview.js) (فراخوانی سریع `fs.exec` و خواندن زنده لاگ) استفاده کنید. برای تست سریع در SSH:
```sh
/usr/bin/pwsentinel start-bench
# باید بلافاصله بدون مکث OK چاپ کند
/usr/bin/pwsentinel bench-status
```

---

## ۳. نمایش `Pending First Check` و `Unknown` در کارت‌های بالای صفحه

### نشانه
بنچمارک تمام می‌شود و جدول‌ها هم نمایش داده می‌شوند، اما کارت بالای داشبورد همچنان `Active PassWall 2 Node: Unknown` و `Latest Benchmark Winner: Pending First Check` نشان می‌دهد.

### علت
* لایه امنیتی RPCD اجازه خواندن خام فایل‌های `/etc/config/` با `fs.read` را نمی‌دهد؛ رابط وب باید از `uci.load()` و دسترسی `"ubus": { "uci": ["get", "set", "commit"] }` در ACL استفاده کند.
* یا مرورگر هنوز فایل جاوااسکریپت قدیمی را از کش می‌خواند (به‌خصوص در قالب **Proton2025** که نسخه ماژول‌ها را به `pkgs_update_time` می‌بندد).

### راه‌حل
```sh
# ۱. بررسی پاسخ UBUS UCI روی روتر:
ubus call uci get '{"config": "pwsentinel", "section": "main", "option": "best_node_name"}'

# ۲. باطل کردن کش قالب Proton2025 و LuCI:
touch /lib/apk/db/installed   # برای OpenWrt 25.x+ (apk)
# یا در opkg: touch /usr/lib/opkg/status
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/
/etc/init.d/rpcd restart
```
سپس در مرورگر **Ctrl+F5** (یا در مک **Cmd+Shift+R**) بزنید.

---

## ۴. خالی بودن جداول نودها یا DNS بعد از رفرش صفحه

### علت و رفع مشکل
1. **عدم دسترسی به `/var/run/pwsentinel/latest_benchmark.json`:** در OpenWrt مسیر `/var/run` لینک به `/tmp/run` است؛ فایل ACL باید هر دو مسیر و همچنین `ubus: { "file": ["read"] }` را داشته باشد.
2. **فیلتر بودن ۱۵ نود اول:** اگر ۱۵ نود اول لیست (بر اساس پینگ TCP) روی سرور یا رنج آی‌پی مسدود باشند، نسخه قدیمی پس از ۱۵ تست متوقف می‌شد و آرایه `nodes` خالی می‌ماند. در نسخه جدید جستجو تا **۳۰ نود** (`target_working * 6`) ادامه می‌یابد، تایم‌اوت کرل به `3s/5s` افزایش یافته و در بدترین حالت ۵ نود برتر فاز ۱ با برچسب `TCP_ONLY` در جدول نشان داده می‌شوند.

---

## ۵. چرا بسیاری از سرورهای DoH خارجی مقدار `ERR_000` می‌دهند؟

### توضیح
تست DNS در سنتینل مستقیماً از بستر اینترنت خام (WAN) و بدون تونل انجام می‌شود. در شبکه‌هایی که فایروال سانسور بسته‌های TLS به دامنه‌های DoH معروف (مانند `dns.google` یا `dns.quad9.net`) را ریست یا دراپ می‌کند، خطای `ERR_000` طبیعی و نشانه مسدود بودن آن سرور روی خط مستقیم شماست. سرورهایی مثل `Cloudflare (1.1.1.1)` که آی‌پی آن‌ها روی DoH پاسخ می‌دهد با زمان واقعی (~۶۰۰ms) نمایش داده شده و به‌عنوان **Best Remote DoH** انتخاب می‌شوند.

---

## ۶. فعال شدن سوئیچ اضطراری Failsafe و خاموش شدن PassWall 2

### توضیح و بازگردانی
اگر ۳ بار متوالی (هر ۲ دقیقه یک‌بار) اینترنت آزاد قطع شود (و سوئیچ پیش‌دستانه در خطای دوم هم نتواند نود سالمی جایگزین کند)، `failsafe.sh` جهت جلوگیری از قطع کامل دسترسی، PassWall 2 را غیرفعال می‌کند (`Emergency Recovery ACTIVATED`).

برای راه‌اندازی مجدد:
1. ابتدا دکمه **`⚡ Run Benchmark Now`** را بزنید تا نودهای سالم فعلی شناسایی شوند.
2. سپس روی **`✅ Apply Recommendation`** کلیک کرده و در صورت نیاز PassWall 2 را مجدداً فعال کنید (`uci set passwall2.@global[0].enabled='1' && uci commit passwall2`).
