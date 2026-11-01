import { supabase } from "@/lib/supabase";

/**
 * نداء الدالّة الطرفية `admin-users` — إنشاء حسابات الدخول وتغيير كلمات
 * المرور والبريد.
 *
 * **لماذا دالّة طرفية لا استعلام مباشر:** إنشاء مستخدمٍ في Supabase Auth
 * يحتاج مفتاح الخدمة، ومن ملكه ملك كلّ بيانات كلّ المنشآت — فلا يوضع في
 * شيفرة المتصفّح. المتصفّح يرسل رمز جلسته، والدالّة تفحص الصلاحية في
 * القاعدة ثمّ تعمل.
 *
 * رسالة الخطأ تُستخرج من جسم الردّ لا من `error.message` وحده: الدالّة تردّ
 * 400 بنصٍّ عربيّ مفهوم («البريد مستخدم»، «كلمة المرور قصيرة»)، وبدون هذا
 * الاستخراج يرى المستخدم «Edge Function returned a non-2xx status code».
 */
const isUnauthorized = (error: unknown, data: unknown) =>
  (error as { context?: { status?: number } } | null)?.context?.status === 401 ||
  (data as { error?: unknown } | null)?.error === "Unauthorized";

export async function callAdminUsers<T = any>(body: Record<string, unknown>): Promise<T> {
  let { data, error } = await supabase.functions.invoke("admin-users", { body });
  // «Unauthorized» = الدالّة لم تتحقّق من رمز الجلسة (انتهى أو تعذّر تجديده —
  // كأن تبقى النافذة مفتوحة طويلًا أو تتعثّر القاعدة لحظةً). يُجدَّد الرمز
  // ويُعاد الطلب مرّةً واحدة قبل إظهار الخطأ.
  if (isUnauthorized(error, data)) {
    const refreshed = await supabase.auth.refreshSession();
    if (!refreshed.error && refreshed.data.session) {
      ({ data, error } = await supabase.functions.invoke("admin-users", { body }));
    }
    if (isUnauthorized(error, data)) {
      throw new Error("انتهت جلسة دخولك أو تعذّر التحقّق منها — سجّل الخروج ثمّ الدخول وأعد المحاولة");
    }
  }
  if (error || (data as any)?.error) {
    let payload: any = data;
    // `context` استجابةٌ في أغلب إصدارات `supabase-js` وكائنٌ عاديّ في بعضها،
    // واستدعاء `clone()` على غير الاستجابة يرمي خطأً يُخفي الخطأ الحقيقيّ.
    const context: any = (error as { context?: unknown } | null)?.context;
    if (!payload && context) {
      payload = await (async () => {
        try {
          if (typeof context.clone === "function") return await context.clone().json();
          if (typeof context.json === "function") return await context.json();
          if (typeof context.text === "string") return JSON.parse(context.text);
          if (typeof context === "object") return context;
        } catch {
          return null;
        }
        return null;
      })();
    }
    const message = String(payload?.error ?? payload?.message ?? "").trim();
    throw new Error(
      message ||
        (error?.message?.includes("Failed to send")
          ? "تعذّر الوصول إلى دالّة admin-users — تأكّد من نشرها على Supabase"
          : error?.message || "تعذّرت العملية"),
    );
  }
  return data as T;
}

export type MemberAccount = { email: string | null; last_sign_in_at: string | null };

export async function fetchMemberAccounts(organizationId: string) {
  const data = await callAdminUsers<{ accounts: Record<string, MemberAccount> }>({
    action: "list",
    organizationId,
  });
  return data.accounts ?? {};
}

export type CreateMemberAccountInput = {
  organizationId: string;
  email: string;
  password: string;
  displayName: string;
  roleKey?: string;
  customRoleId?: string | null;
  branchId?: string | null;
  employeeId?: string | null;
  memberKind?: "employee" | "special";
};

export async function createMemberAccount(input: CreateMemberAccountInput) {
  return callAdminUsers<{ userId: string; email: string; created: boolean }>({
    action: "create",
    organizationId: input.organizationId,
    email: input.email,
    password: input.password,
    displayName: input.displayName,
    roleKey: input.roleKey ?? "employee",
    customRoleId: input.customRoleId ?? null,
    branchId: input.branchId ?? null,
    employeeId: input.employeeId ?? null,
    memberKind: input.memberKind ?? "employee",
  });
}

export async function setMemberPassword(organizationId: string, userId: string, password: string) {
  return callAdminUsers<{ ok: true }>({ action: "set_password", organizationId, userId, password });
}

export async function setMemberEmail(organizationId: string, userId: string, email: string) {
  return callAdminUsers<{ ok: true; email: string }>({ action: "set_email", organizationId, userId, email });
}
