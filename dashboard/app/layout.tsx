import '@fontsource/ibm-plex-sans-arabic/400.css';
import '@fontsource/ibm-plex-sans-arabic/600.css';
import './globals.css';
import { cookies } from 'next/headers';
import { brand } from '@/lib/server';
import { theme } from './theme';

export async function generateMetadata() { return { title: (await brand()).name }; }
export default async function Layout({ children }: { children: React.ReactNode }) {
  const b = await brand(), dark = (await cookies()).get('theme')?.value === 'dark';
  return <html lang="ar" dir="rtl" data-theme={dark ? 'dark' : 'light'} style={{ '--brand': b.color } as React.CSSProperties}><body>{children}
    <form action={theme}><button aria-label="تبديل الوضع الفاتح والداكن" className="ghost fixed bottom-3 left-3 z-10 !px-3" style={{ background: 'var(--card)' }}>{dark ? '☀' : '☾'}</button></form></body></html>;
}
