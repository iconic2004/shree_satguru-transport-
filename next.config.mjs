/**
 * Build/dev-time guard for Supabase key configuration. Runs after Next.js has
 * loaded .env* files. Messages contain variable NAMES only — never values.
 */
function jwtRole(value) {
  const parts = String(value).split('.')
  if (parts.length !== 3) return null
  try {
    return JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8')).role ?? null
  } catch {
    return null
  }
}

/** @param {Record<string, string | undefined>} [env] */
export function checkSupabaseEnv(env = process.env) {
  const errors = []

  // Anything NEXT_PUBLIC_* is embedded in browser bundles.
  for (const name of Object.keys(env)) {
    if (/^NEXT_PUBLIC_SUPABASE_.*(SECRET|SERVICE_ROLE)/.test(name)) {
      errors.push(`${name}: a secret key must never use the NEXT_PUBLIC_ prefix (it would be shipped to browsers). Use SUPABASE_SECRET_KEY.`)
    }
  }

  const publishable = env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY || env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (publishable && (publishable.startsWith('sb_secret_') || jwtRole(publishable) === 'service_role')) {
    errors.push('NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY contains a SECRET key. Put the sb_publishable_… key there instead.')
  }

  const secret = env.SUPABASE_SECRET_KEY || env.SUPABASE_SERVICE_ROLE_KEY
  if (secret && (secret.startsWith('sb_publishable_') || jwtRole(secret) === 'anon')) {
    errors.push('SUPABASE_SECRET_KEY contains a publishable key. Put the sb_secret_… key there instead.')
  }

  if (errors.length) {
    throw new Error(`Invalid Supabase environment configuration:\n - ${errors.join('\n - ')}`)
  }

  const legacy = [
    ['NEXT_PUBLIC_SUPABASE_ANON_KEY', 'NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY'],
    ['SUPABASE_SERVICE_ROLE_KEY', 'SUPABASE_SECRET_KEY'],
  ].filter(([oldName, newName]) => env[oldName] && !env[newName])
  if (legacy.length) {
    console.warn(
      `[supabase] Using legacy env var name(s): ${legacy.map(([o, n]) => `${o} (rename to ${n})`).join(', ')}`
    )
  }
}

checkSupabaseEnv()

/**
 * Content-Security-Policy. Next.js inlines its bootstrap scripts, so
 * 'unsafe-inline' is required for scripts without per-request nonces; dev mode
 * additionally needs 'unsafe-eval'. Network access is limited to this site and
 * the configured Supabase project.
 */
function contentSecurityPolicy() {
  let supabaseOrigin = 'https://*.supabase.co'
  try {
    if (process.env.NEXT_PUBLIC_SUPABASE_URL) supabaseOrigin = new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin
  } catch {
    // keep the wildcard
  }
  const wsOrigin = supabaseOrigin.replace(/^http/, 'ws')
  const dev = process.env.NODE_ENV !== 'production'
  return [
    "default-src 'self'",
    `script-src 'self' 'unsafe-inline'${dev ? " 'unsafe-eval'" : ''}`,
    "style-src 'self' 'unsafe-inline'",
    `img-src 'self' data: blob: ${supabaseOrigin}`,
    "font-src 'self' data:",
    `connect-src 'self' ${supabaseOrigin} ${wsOrigin}${dev ? ' ws://localhost:* http://localhost:*' : ''}`,
    "object-src 'none'",
    "base-uri 'self'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ].join('; ')
}

/** @type {import('next').NextConfig} */
const nextConfig = {
  // Optional separate output folder (e.g. for a verification build while `next dev`
  // is using .next). Defaults to the standard .next.
  distDir: process.env.NEXT_DIST_DIR || '.next',
  reactStrictMode: true,
  poweredByHeader: false,
  webpack: (config) => {
    // The persistent build cache makes rebuilds much faster, so it is ON by default.
    // It was once disabled because OneDrive locked the cache files; if the project
    // is inside a OneDrive-synced folder again, set NEXT_DISABLE_WEBPACK_CACHE=1.
    if (process.env.NEXT_DISABLE_WEBPACK_CACHE === '1') {
      config.cache = false;
    }
    return config;
  },
  // Turbopack (used by `npm run dev`) needs no custom settings; the webpack hook
  // above only applies to webpack builds.
  turbopack: {},
  experimental: {
    // Only bundle the icons / helpers each page actually imports.
    optimizePackageImports: ['lucide-react', 'date-fns', 'recharts', '@tanstack/react-table'],
  },
  images: {
    // The app does not use next/image: switch the /_next/image optimizer off
    // entirely (it is the attack surface of several Next.js advisories).
    unoptimized: true,
  },
  async headers() {
    return [
      {
        source: '/:path*',
        headers: [
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          // Odometer photos use <input capture>, which opens the native camera
          // app and is not affected by this policy.
          { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=()' },
          { key: 'Content-Security-Policy', value: contentSecurityPolicy() },
          ...(process.env.NODE_ENV === 'production'
            ? [{ key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' }]
            : []),
        ],
      },
    ];
  },
};

export default nextConfig;
