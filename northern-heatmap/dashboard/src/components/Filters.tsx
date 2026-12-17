import Link from "next/link";
import { SOURCES, SOURCE_LABEL, type Source } from "@/lib/db";

export function SourceFilter({ base, current, extra = "" }: { base: string; current: Source; extra?: string }) {
  return (
    <div className="filters" role="group" aria-label="Nguồn traffic">
      {SOURCES.map((s) => (
        <Link key={s} href={`${base}?src=${s}${extra}`} aria-current={current === s}>{SOURCE_LABEL[s]}</Link>
      ))}
    </div>
  );
}
export const Tag = ({ s }: { s: string }) => <span className={`tag t-${s}`}>{SOURCE_LABEL[s] ?? s}</span>;
export const Empty = ({ children }: { children: React.ReactNode }) => <div className="empty">{children}</div>;
