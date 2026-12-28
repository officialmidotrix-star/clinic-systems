export type F = [string, string, 'text' | 'number' | 'bool' | 'time' | 'color'];
export const S: Record<string, { title: string; f: F[] }> = {
  clinic: { title: 'العيادة', f: [['name', 'اسم العيادة', 'text'], ['google_review_url', 'رابط تقييم Google', 'text'], ['emergency_number', 'رقم الطوارئ', 'text'], ['currency', 'العملة', 'text'], ['country_code', 'رمز دولة الهاتف (مثل 971)', 'text'], ['color', 'اللون الرئيسي', 'color']] },
  rules: { title: 'التذكيرات والمتابعة', f: [['send_from', 'بداية ساعات الإرسال', 'time'], ['send_to', 'نهاية ساعات الإرسال', 'time'], ['auto_no_show', 'تعليم عدم الحضور تلقائياً', 'bool'],
    ['no_show_grace_min', 'مهلة عدم الحضور (دقيقة)', 'number'], ['risk_threshold', 'مرات الغياب لوسم الخطر', 'number'], ['dormant_days', 'أيام الانقطاع', 'number'],
    ['handoff_timeout_min', 'مهلة الرد قبل التصعيد (دقيقة)', 'number'], ['review_after_days', 'طلب التقييم بعد (أيام)', 'number'], ['marketing_daily_cap', 'حد الرسائل التسويقية يومياً', 'number'], ['escalation_phone', 'رقم تنبيهات المسؤول', 'text']] },
  channels: { title: 'قنوات Meta', f: [['whatsapp_phone_number_id', 'معرّف رقم واتساب (Phone number ID)', 'text'], ['graph_url', 'عنوان Graph API', 'text'], ['media_base_url', 'عنوان صور قبل/بعد (اختياري)', 'text']] },
  ai_model: { title: 'الذكاء الاصطناعي', f: [['enabled', 'مفعّل', 'bool'], ['model', 'اسم النموذج', 'text']] },
  demo_mode: { title: 'وضع الديمو', f: [['enabled', 'مفعّل', 'bool'], ['message_limit', 'رسائل لكل مجرّب', 'number'], ['owner_phone', 'رقم تنبيه المجرّبين', 'text']] },
};
export const DAYS = ['الأحد', 'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت'];
