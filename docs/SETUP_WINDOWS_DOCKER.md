# نظام العيادة: التشغيل على Windows بـ Docker

> **لم يُختبر Docker في بيئة البناء.** ملفات Docker كُتبت بعناية لكنها تحتاج تجربتك الأولى. باقي النظام (القاعدة، المسارات، اللوحة) مختبر.

## 1) التجهيز مرة واحدة
1. فعّل الـVirtualization من BIOS إن لزم، ثم ثبّت **Docker Desktop** (اختر WSL 2).
2. افتح PowerShell كمدير ونفّذ: `wsl --install` ثم أعد التشغيل (يُثبَّت Ubuntu).
3. فك ضغط المشروع في `C:\clinic`.

## 2) تشغيل عيادة
افتح **Ubuntu** من قائمة ابدأ ونفّذ:
```
cd /mnt/c/clinic
bash scripts/new_clinic.sh smile "عيادة الابتسامة" you@example.com
docker compose --env-file clinics/smile/.env -p smile up -d --build
docker compose --env-file clinics/smile/.env -p smile --profile tools run --rm init
```
أول بناء يستغرق عدة دقائق. الأمر الأخير ينشئ قاعدة العيادة **فارغة** ويطبع كلمة مرور المدير (محفوظة أيضاً في `clinics/smile/.env`).
- اللوحة: http://localhost:3100 (ادخل بالبريد وكلمة المرور).
- لتجربة ببيانات وهمية فقط: `docker compose --env-file clinics/smile/.env -p smile --profile tools run --rm seed`.
- عيادة ثانية: أعد الأمر الأول باسم مختلف (منافذ وأسرار مستقلة). **لكل عيادة نسخة مستقلة تماماً.**

## 3) ربط n8n (مرة لكل عيادة)
1. افتح http://localhost:5678 وأنشئ حساب المالك.
2. Workflows ثم Import from File، واستورد من مجلد `n8n/` الأربعة: `send-message` ثم `wf-inbound` ثم `wf-scheduler` ثم `wf-staff-api`.
3. Credentials، أنشئ أربعة بهذه الأسماء بالضبط:
   - **Clinic Postgres**: Host `db`، Port `5432`، Database `clinic`، User `n8n_user`، Password = `N8N_DB_PASSWORD` من ملف `.env`، SSL: disable.
   - **AI provider** (OpenAI): مفتاح مزودك، وBase URL إن كان مزوداً متوافقاً (مثل Groq).
   - **Meta token** (Header Auth): Name `Authorization`، Value `Bearer ` ثم الرمز.
   - **Embeddings key** (Header Auth): Name `Authorization`، Value `Bearer ` ثم المفتاح.
4. افتح كل مسار، اختر الـCredentials في عقده، ثم **Publish** للأربعة.
5. في اللوحة، **الإعدادات**: ضع اسم نموذج الذكاء (فارغاً = كل شيء يتحول لموظف)، والدوام، ومعرّف رقم واتساب، ورقم تنبيهات المسؤول.

## 4) استيراد مرضى من CSV
ضع الملف في مجلد `import` (انظر `patients.example.csv`: الاسم، الهاتف، آخر زيارة، موعد قادم، الخدمة، الطبيب). ثم:
```
docker compose --env-file clinics/smile/.env -p smile --profile tools run --rm tools scripts/import_patients.mjs import/patients.csv
```
هذا **معاينة** تعرض الجديد والمكرر والمرفوض بأسبابه ولا يحفظ شيئاً. للحفظ أضف `--commit`. لا تُسجَّل أي موافقة تسويقية للمستوردين.

## 5) ربط واتساب التجريبي من Meta
> أسماء القوائم عند Meta تتغير؛ اتبع المعنى. هذه الخطوات **لم تُجرَّب** مع حساب Meta حقيقي.
1. ادخل developers.facebook.com بحساب فيسبوك، ثم **My Apps ← Create App**، اختر نوع Business، وسمِّه.
2. أضف المنتج **WhatsApp** وأكمل الإعداد (يربط حساب أعمال).
3. **WhatsApp ← API Setup**: ستجد **رقماً تجريبياً مجانياً**، و**Phone number ID**، ورمز وصول **مؤقتاً (24 ساعة)**.
4. في خانة **To** أضف رقم هاتفك الشخصي وأدخل رمز التحقق. الرقم التجريبي يراسل أرقاماً مضافة فقط (حتى 5).
5. Meta تحتاج عنوان **HTTPS عاماً**. شغّل نفقاً مثل ngrok: `ngrok http 5678`، وانسخ العنوان `https://....ngrok-free.app` إلى `PUBLIC_N8N_URL` في ملف `.env`، ثم أعد تشغيل n8n: `docker compose --env-file clinics/smile/.env -p smile up -d n8n`.
6. **App settings ← Basic**: انسخ **App secret** إلى `META_APP_SECRET` في `.env` (يوقّع Meta به كل رسالة، وبدونه يرفض النظام كل شيء)، وأعد تشغيل n8n.
7. **WhatsApp ← Configuration ← Webhook ← Edit**: Callback URL = `PUBLIC_N8N_URL` + `/webhook/clinic-inbound`، وVerify token = قيمة `META_VERIFY_TOKEN` من `.env`، ثم **Verify and save**. ثم في **Webhook fields** اشترك في **messages**.
8. في n8n حدّث Credential **Meta token** بالرمز المؤقت. وفي اللوحة، **الإعدادات ← قنوات Meta** ضع **Phone number ID**.
9. من هاتفك المضاف أرسل رسالة للرقم التجريبي. يجب أن تصل لـ«المحادثات» في اللوحة، ويرد المساعد إن كان نموذج الذكاء مضبوطاً.
10. **الرمز المؤقت ينتهي بعد 24 ساعة.** للدائم: Business Settings ← Users ← **System users** ← أنشئ مستخدماً وأضف التطبيق وولّد رمزاً بصلاحيتي `whatsapp_business_messaging` و`whatsapp_business_management`، وضعه في Credential **Meta token**.
11. قوالب التذكير والمتابعة تُنشأ وتُعتمد من **WhatsApp Manager** (نصوصها في اللوحة ← البيانات ← قوالب الرسائل)، ثم تعلّمها «معتمد» هناك. الإرسال خارج 24 ساعة بدونها يُرفض عمداً.
- إنستغرام وماسنجر: المسار جاهز في n8n لكن **خطوات ربطهما لم تُكتب بعد**.

## النسخ الاحتياطي والاستعادة
- نسخة يومية (جدولها في Windows Task Scheduler أو cron): `docker compose --env-file clinics/smile/.env -p smile exec -T db pg_dump -U postgres -Fc --no-owner clinic > smile-$(date +%F).dump`. السكربت `scripts/backup.sh` يفعل ذلك على خادم عادي مع التدوير (آخر 14 نسخة) ويتحقق أن الملف قابل للقراءة.
- **جرّب الاستعادة مرة قبل أن تحتاجها.** على خادم جديد: شغّل `init` (ينشئ الأدوار وقاعدة فارغة) ثم `pg_restore --clean --if-exists --no-owner -d clinic ملف.dump`. اختُبر هذا المسار على خادم عادي.
- احفظ ملف `.env` مع النسخة (فيه مفتاح تشفير n8n وكلمات المرور). ومجلد n8n (الـCredentials) يحتاج نسخه هو أيضاً: volume `n8n`.

## أمان لا تتجاوزه
- لا تعرّض `/webhook/staff-api` للعامة (نفق ngrok يكشف كل المسارات؛ التوقيع هو الحماية).
- ملف `.env` فيه كل الأسرار: لا ترسله لأحد.
- قاعدة بيانات كل عيادة تبقى على خادمها. بيانات الصحة ونقلها خارج الدولة تخضع لقوانين بلدك، وهذا ليس استشارة قانونية.
