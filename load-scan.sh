#!/bin/bash
#
# wp-load-analyzer.sh
# --------------------------------------------------------------------
# تحلیل لاگ‌های یک دامنه در DirectAdmin برای پیدا کردن دلیل پرمصرف بودن
# فرض: همه سایت‌ها وردپرسی‌اند و مسیر لاگ‌ها همیشه:
#   /var/log/httpd/domains/<domain>.log        (access log)
#   /var/log/httpd/domains/<domain>.error.log  (error log)
#
# استفاده:
#   ./wp-load-analyzer.sh domain.com [تعداد ردیف نمایش]
#   مثال: ./wp-load-analyzer.sh example.com 20
# --------------------------------------------------------------------

set -u

# ---------- تنظیمات ----------
LOG_DIR="/var/log/httpd/domains"
TOP="${2:-15}"          # چند ردیف در هر بخش نشان داده شود (پیش‌فرض 15)

# رنگ‌ها (اگر ترمینال پشتیبانی نکند خالی می‌شوند)
if [ -t 1 ]; then
  B=$'\e[1m'; C=$'\e[36m'; Y=$'\e[33m'; G=$'\e[32m'; R=$'\e[31m'; N=$'\e[0m'
else
  B=""; C=""; Y=""; G=""; R=""; N=""
fi

# ---------- ورودی ----------
DOMAIN="${1:-}"
if [ -z "$DOMAIN" ]; then
  echo "استفاده: $0 <domain.com> [تعداد ردیف]"
  echo "مثال : $0 example.com 20"
  exit 1
fi

ACCESS_LOG="${LOG_DIR}/${DOMAIN}.log"
ERROR_LOG="${LOG_DIR}/${DOMAIN}.error.log"

# ---------- تابع خواندن لاگ (شامل فایل‌های چرخانده‌شده و gzip) ----------
# لاگ اصلی + هر لاگ چرخانده‌شده (.log.1 , .log.2.gz و ...) را با هم می‌خواند
read_access() {
  local base="$ACCESS_LOG"
  # فایل‌های gzip
  for f in "${base}".*.gz; do
    [ -e "$f" ] && zcat "$f" 2>/dev/null
  done
  # فایل‌های چرخانده‌شده غیر gzip
  for f in "${base}".[0-9]*; do
    [ -e "$f" ] || continue
    case "$f" in *.gz) continue;; esac
    cat "$f" 2>/dev/null
  done
  # لاگ فعلی
  [ -f "$base" ] && cat "$base" 2>/dev/null
}

hr() { printf "%s\n" "------------------------------------------------------------"; }
section() { echo; echo "${B}${C}### $1${N}"; hr; }

# ---------- بررسی وجود فایل ----------
if [ ! -f "$ACCESS_LOG" ]; then
  echo "${R}فایل access log پیدا نشد:${N} $ACCESS_LOG"
  echo "دامنه را درست وارد کرده‌اید؟ محتوای پوشه:"
  ls -1 "$LOG_DIR" 2>/dev/null | grep -i "$DOMAIN" || echo "  (چیزی با این نام یافت نشد)"
  exit 1
fi

# محاسبه یک‌باره‌ی کل خطوط لاگ در یک فایل موقت تا چند بار دیسک خوانده نشود
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
read_access > "$TMP"

TOTAL=$(wc -l < "$TMP")

echo "${B}${G}تحلیل مصرف دامنه: ${DOMAIN}${N}"
echo "access log : $ACCESS_LOG"
echo "error  log : $ERROR_LOG"
echo "تعداد کل درخواست‌های تحلیل‌شده: ${B}${TOTAL}${N}"

if [ "$TOTAL" -eq 0 ]; then
  echo "${Y}لاگ خالی است؛ چیزی برای تحلیل نیست.${N}"
  exit 0
fi

# بازه زمانی لاگ (اولین و آخرین رکورد)
FIRST=$(head -1 "$TMP" | awk '{gsub(/\[/,"",$4); print $4}')
LAST=$(tail -1 "$TMP" | awk '{gsub(/\[/,"",$4); print $4}')
echo "بازه زمانی: ${FIRST}  تا  ${LAST}"

# ====================================================================
# 1) پربازدیدترین IP ها
# ====================================================================
section "۱) پربازدیدترین IP ها (تعداد درخواست)"
awk '{print $1}' "$TMP" | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{printf "%8s  %s\n", $1, $2}'

# ====================================================================
# 2) پرمصرف‌ترین IP ها از نظر پهنای باند (مجموع بایت ارسالی)
# ====================================================================
section "۲) پرمصرف‌ترین IP ها از نظر پهنای باند"
awk '{ b=$10; if (b=="-" || b=="") b=0; sum[$1]+=b }
     END { for (ip in sum) printf "%s %s\n", sum[ip], ip }' "$TMP" \
  | sort -rn | head -n "$TOP" \
  | awk '{ mb=$1/1048576; printf "%10.2f MB   %s\n", mb, $2 }'

# ====================================================================
# 3) پربازدیدترین مسیرها (URL)
# ====================================================================
section "۳) پربازدیدترین مسیرها (کل درخواست‌ها)"
awk '{print $7}' "$TMP" | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{printf "%8s  %s\n", $1, $2}'

# ====================================================================
# 4) پربازدیدترین مسیرهای «داینامیک» (حذف فایل‌های استاتیک)
#    این مهم‌ترین بخش برای پیدا کردن بار CPU/PHP است
# ====================================================================
section "۴) پربازدیدترین مسیرهای داینامیک (بدون css/js/عکس/فونت)"
awk '{print $7}' "$TMP" \
  | grep -viE '\.(css|js|jpe?g|png|gif|webp|svg|ico|woff2?|ttf|eot|map|mp4|webm|pdf|zip)(\?|$)' \
  | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{printf "%8s  %s\n", $1, $2}'

# ====================================================================
# 5) نقاط داغ وردپرس (منابع رایج ایجاد بار)
# ====================================================================
section "۵) نقاط داغ وردپرس"
for target in "wp-login.php" "xmlrpc.php" "wp-cron.php" "admin-ajax.php" "wp-json" "/?s="; do
  cnt=$(grep -c -- "$target" "$TMP")
  printf "  %-16s : %s\n" "$target" "$cnt"
done

echo
echo "${Y}» IP هایی که بیشترین حمله/درخواست به wp-login.php و xmlrpc.php دارند:${N}"
grep -E 'wp-login\.php|xmlrpc\.php' "$TMP" \
  | awk '{print $1}' | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{printf "%8s  %s\n", $1, $2}'

echo
echo "${Y}» پرتکرارترین action های admin-ajax.php (منبع رایج کندی وردپرس):${N}"
grep 'admin-ajax\.php' "$TMP" \
  | grep -oE 'action=[a-zA-Z0-9_\-]+' \
  | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{printf "%8s  %s\n", $1, $2}'

# ====================================================================
# 6) توزیع متد HTTP (POST ها معمولاً سنگین‌ترند)
# ====================================================================
section "۶) توزیع متد HTTP"
awk '{gsub(/"/,"",$6); print $6}' "$TMP" | sort | uniq -c | sort -rn \
  | awk '{printf "%8s  %s\n", $1, $2}'

echo
echo "${Y}» پرتکرارترین مسیرهای POST:${N}"
awk '{gsub(/"/,"",$6); if ($6=="POST") print $7}' "$TMP" \
  | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{printf "%8s  %s\n", $1, $2}'

# ====================================================================
# 7) توزیع کد وضعیت (خطاهای 5xx و 4xx زیاد = مشکل)
# ====================================================================
section "۷) توزیع کد وضعیت HTTP"
awk '{print $9}' "$TMP" | sort | uniq -c | sort -rn \
  | awk '{printf "%8s  %s\n", $1, $2}'

# ====================================================================
# 8) پرتکرارترین User-Agent ها (بات‌ها/کراولرها)
# ====================================================================
section "۸) پرتکرارترین User-Agent ها"
awk -F'"' '{print $6}' "$TMP" | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{$1=$1; c=$1; $1=""; printf "%8s %s\n", c, $0}'

echo
echo "${Y}» درخواست‌های بات‌های شناخته‌شده:${N}"
awk -F'"' '{print $6}' "$TMP" \
  | grep -iE 'bot|crawl|spider|slurp|bing|yandex|ahrefs|semrush|mj12|dotbot|petalbot' \
  | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{$1=$1; c=$1; $1=""; printf "%8s %s\n", c, $0}'

# ====================================================================
# 9) تشخیص پیک ترافیک (درخواست در هر دقیقه)
# ====================================================================
section "۹) شلوغ‌ترین دقیقه‌ها (تشخیص پیک ناگهانی)"
# فرمت تاریخ apache: [21/Jul/2026:13:45:30 -> تا دقیقه برش می‌زنیم
awk '{ t=$4; gsub(/\[/,"",t); sub(/:[0-9][0-9]$/,"",t); print t }' "$TMP" \
  | sort | uniq -c | sort -rn | head -n "$TOP" \
  | awk '{printf "%8s req   %s\n", $1, $2}'

section "۹-الف) توزیع درخواست بر حسب ساعت"
awk '{ t=$4; gsub(/\[/,"",t); sub(/:[0-9][0-9]:[0-9][0-9]$/,"",t); print t }' "$TMP" \
  | sort | uniq -c | sort -n \
  | awk '{printf "%8s req   %s\n", $1, $2}'

# ====================================================================
# 10) تحلیل error log
# ====================================================================
section "۱۰) تحلیل Error Log"
if [ -f "$ERROR_LOG" ]; then
  ELINES=$(wc -l < "$ERROR_LOG")
  echo "تعداد کل خطوط error log: ${B}${ELINES}${N}"

  echo
  echo "${Y}» پرتکرارترین PHP Fatal/Warning ها:${N}"
  grep -iE 'PHP (Fatal error|Warning|Parse error)|Allowed memory size|Maximum execution time' "$ERROR_LOG" 2>/dev/null \
    | sed -E 's/^\[[^]]*\] //' \
    | sort | uniq -c | sort -rn | head -n "$TOP" \
    | awk '{c=$1; $1=""; printf "%6s  %s\n", c, $0}'

  echo
  echo "${Y}» خطاهای «حافظه تمام‌شده» و «تایم‌اوت» (نشانه اسکریپت سنگین):${N}"
  echo -n "  Allowed memory size (اتمام حافظه): "
  grep -ic 'Allowed memory size' "$ERROR_LOG" 2>/dev/null || echo 0
  echo -n "  Maximum execution time (تایم‌اوت): "
  grep -ic 'Maximum execution time' "$ERROR_LOG" 2>/dev/null || echo 0

  echo
  echo "${Y}» آخرین ۱۵ خطای ثبت‌شده:${N}"
  tail -n 15 "$ERROR_LOG" 2>/dev/null
else
  echo "${Y}error log پیدا نشد:${N} $ERROR_LOG"
fi

# ====================================================================
# جمع‌بندی
# ====================================================================
section "جمع‌بندی سریع"
echo "• اگر در بخش ۵ اعداد wp-login/xmlrpc بالاست  => احتمالاً حمله brute-force؛"
echo "  آن IP ها را در فایروال (csf/BFM) ببندید یا xmlrpc را غیرفعال کنید."
echo "• اگر admin-ajax.php یا wp-cron.php زیاد است => افزونه‌ی سنگین یا کران؛"
echo "  wp-cron را غیرفعال و با کران واقعی سرور جایگزین کنید."
echo "• اگر یک بات (بخش ۸) درخواست زیادی دارد => در robots یا فایروال محدودش کنید."
echo "• اگر یک مسیر داینامیک خاص (بخش ۴) بار زیادی دارد => همان صفحه/کوئری را کش کنید."
echo "• خطاهای «memory» و «execution time» در بخش ۱۰ => اسکریپت/افزونه‌ی مشکل‌دار."
echo
echo "${G}پایان تحلیل ${DOMAIN}${N}"
