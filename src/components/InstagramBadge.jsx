import { Icon } from './icons.jsx'
import { INSTAGRAM_URL, INSTAGRAM_HANDLE } from '../lib/socialLinks.js'

// Aurora-edged follow chip for the TikCal Instagram. A 1px gradient border
// (outer span = gradient, inner = ink fill), mono handle, and an arrow that
// kicks up-right with a violet glow on hover. Plain link: no embed script.
// `compact` trims padding for the footer column.
export default function InstagramBadge({ compact = false, className = '' }) {
  const pad = compact ? 'px-3 py-2 gap-2' : 'px-4 py-3 gap-3'
  return (
    <a
      href={INSTAGRAM_URL}
      target="_blank"
      rel="noopener noreferrer"
      aria-label={`TikCal on Instagram, ${INSTAGRAM_HANDLE} (opens in a new tab)`}
      className={`group relative inline-flex rounded-xl p-px bg-gradient-to-r from-aurora via-violet to-iris
                  shadow-[0_6px_22px_-10px_rgba(192,75,255,0.55)]
                  hover:shadow-[0_10px_32px_-6px_rgba(192,75,255,0.8)]
                  focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-violet
                  transition-shadow duration-300 ${className}`}
    >
      <span className={`relative inline-flex items-center ${pad} rounded-[11px] bg-ink overflow-hidden`}>
        {/* Sheen that sweeps across on hover; skipped for reduced motion. */}
        <span
          aria-hidden="true"
          className="pointer-events-none absolute inset-y-0 -left-1/2 w-1/3 -skew-x-12
                     bg-gradient-to-r from-transparent via-white/10 to-transparent
                     translate-x-0 group-hover:translate-x-[420%] transition-transform duration-700 ease-out
                     motion-reduce:hidden"
        />
        <Icon
          name="instagram-logo"
          size={compact ? 17 : 20}
          className="text-aurora group-hover:text-white transition-colors"
        />
        <span className="flex flex-col leading-none text-left">
          {!compact && (
            <span className="font-mono text-[9.5px] tracking-[0.22em] text-violet mb-1.5">FOLLOW THE NIGHT</span>
          )}
          <span className="font-mono text-[12px] tracking-[0.14em] uppercase text-[#eef6f7]">
            {INSTAGRAM_HANDLE}
          </span>
        </span>
        <Icon
          name="arrow-up-right-bold"
          size={compact ? 12 : 14}
          className="text-violet group-hover:text-aurora transition duration-300
                     group-hover:translate-x-0.5 group-hover:-translate-y-0.5 motion-reduce:transform-none"
        />
      </span>
    </a>
  )
}
