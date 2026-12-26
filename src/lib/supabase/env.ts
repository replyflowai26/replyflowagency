type SupabaseEnvironment = {
  url: string
  publishableKey: string
}

function readSupabaseEnvironment(): SupabaseEnvironment | null {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY

  if (!url || !publishableKey) {
    return null
  }

  return { url, publishableKey }
}

export function hasSupabaseEnvironment(): boolean {
  return readSupabaseEnvironment() !== null
}

export function getSupabaseEnvironment(): SupabaseEnvironment {
  const environment = readSupabaseEnvironment()

  if (!environment) {
    throw new Error(
      "Missing NEXT_PUBLIC_SUPABASE_URL or NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY."
    )
  }

  return environment
}
