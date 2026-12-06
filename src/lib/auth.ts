import { create } from 'zustand';
import { supabase } from '@/integrations/supabase/client';
import { db } from '@/lib/supabase-db';

// 登录走 Supabase Auth。Auth 里的邮箱是由用户名生成的虚拟地址（不能收信），
// 用户只需输入用户名；这里统一转小写并拼上后缀。
export const VIRTUAL_EMAIL_DOMAIN = 'virtual.awander.invalid';
export const usernameToEmail = (username: string) =>
  `${username.trim().toLowerCase()}@${VIRTUAL_EMAIL_DOMAIN}`;

interface AuthState {
  userId: string | null;
  username: string | null;
  displayName: string | null;
  isAdmin: boolean;
  currentProductId: string | null;
  isLoggedIn: boolean;
  loading: boolean;
  setProduct: (productId: string) => void;
  login: (username: string, password: string) => Promise<{ ok: boolean; error?: string }>;
  logout: () => Promise<void>;
  initialize: () => void;
}

const signedOut = {
  userId: null,
  username: null,
  displayName: null,
  isAdmin: false,
  currentProductId: null,
  isLoggedIn: false,
  loading: false,
};

// 用户资料（显示名、是否管理员）仍从 public.users 读取，id 与 auth.users 相同
const loadProfile = async (userId: string) => {
  const { data, error } = await db
    .from('users')
    .select('id, username, display_name, is_admin')
    .eq('id', userId)
    .maybeSingle();
  if (error) throw error;
  return data as { id: string; username: string; display_name: string; is_admin: boolean | null } | null;
};

let initialized = false;

export const useAuth = create<AuthState>((set, get) => ({
  userId: null,
  username: null,
  displayName: null,
  isAdmin: false,
  currentProductId: null,
  isLoggedIn: false,
  loading: true,

  setProduct: (productId: string) => {
    set({ currentProductId: productId });
  },

  login: async (username, password) => {
    const { data, error } = await supabase.auth.signInWithPassword({
      email: usernameToEmail(username),
      password,
    });
    if (error || !data.user) {
      return { ok: false, error: '用户名或密码错误' };
    }
    try {
      const profile = await loadProfile(data.user.id);
      if (!profile) {
        await supabase.auth.signOut();
        return { ok: false, error: '账号资料缺失，请联系管理员' };
      }
      set({
        userId: profile.id,
        username: profile.username,
        displayName: profile.display_name,
        isAdmin: profile.is_admin ?? false,
        isLoggedIn: true,
        loading: false,
      });
      return { ok: true };
    } catch {
      await supabase.auth.signOut();
      return { ok: false, error: '登录失败，请稍后再试' };
    }
  },

  logout: async () => {
    await supabase.auth.signOut();
    set({ ...signedOut });
  },

  initialize: () => {
    if (initialized) return;
    initialized = true;

    // 清掉旧版自建登录留下的本地登录状态（已不再使用）
    localStorage.removeItem('auth_session');

    const applySession = async (userId: string | null) => {
      if (!userId) {
        set({ ...signedOut });
        return;
      }
      if (get().isLoggedIn && get().userId === userId) {
        set({ loading: false });
        return;
      }
      try {
        const profile = await loadProfile(userId);
        if (!profile) {
          await supabase.auth.signOut();
          set({ ...signedOut });
          return;
        }
        set({
          userId: profile.id,
          username: profile.username,
          displayName: profile.display_name,
          isAdmin: profile.is_admin ?? false,
          isLoggedIn: true,
          loading: false,
        });
      } catch {
        set({ ...signedOut });
      }
    };

    supabase.auth.getSession().then(({ data }) => {
      applySession(data.session?.user.id ?? null);
    });

    supabase.auth.onAuthStateChange((event, session) => {
      if (event === 'SIGNED_OUT') {
        set({ ...signedOut });
      } else if (event === 'SIGNED_IN' && session?.user) {
        // 回调里不要 await Supabase 调用（官方建议），放到下一轮执行
        setTimeout(() => applySession(session.user.id), 0);
      }
    });
  },
}));
