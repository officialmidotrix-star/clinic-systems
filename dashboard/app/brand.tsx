import { brand } from '@/lib/server';
export default async function Brand({ size = '' }: { size?: string }) {
  const b = await brand();
  return b.logo ? <img src="/logo" alt={b.name} className={`av !rounded-xl object-cover ${size}`} />
    : <span className={`av !rounded-xl text-white ${size}`} style={{ background: 'var(--brand)' }}>{b.name[0]}</span>;
}
