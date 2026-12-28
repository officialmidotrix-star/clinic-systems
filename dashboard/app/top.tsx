import Link from 'next/link';
import Brand from './brand';
import { logout } from './inbox/actions';
export default function Top({ title }: { title: string }) {
  return <header className="flex flex-wrap items-center gap-2"><Brand /><b className="me-auto">{title}</b>
    {[['/', 'الرئيسية'], ['/inbox', 'المحادثات'], ['/appointments', 'المواعيد'], ['/data', 'البيانات'], ['/reports', 'التقارير'], ['/settings', 'الإعدادات']].map(([h, l]) => <Link key={h} href={h} className="ghost">{l}</Link>)}
    <form action={logout}><button className="ghost">خروج</button></form></header>;
}
