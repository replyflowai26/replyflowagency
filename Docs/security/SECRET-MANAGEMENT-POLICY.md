# SECRET MANAGEMENT POLICY

## Approved secret storage locations
- **Local development:** Use .env.local (gitignored). Never commit .env* files.
- **Staging/Production:** Use platform secret managers (Vercel/hosting secrets, Supabase secrets, CI secrets). Never store in repo.
- **CI/CD:** Use GitHub Secrets or equivalent. Never log secrets.
- **Examples:** Only .env.example may be tracked (no real values).

## Safe local development practices
- Copy .env.example to .env.local and fill values locally.
- Never echo/print env vars in logs or scripts.
- Use service-role keys only on server-side code paths.
- Rotate secrets if exposed.

## Git exclusion rules
- .gitignore ignores .env* with exception !.env.example.
- Only .env.example is tracked. No .env files tracked.
- Verify with git ls-files | grep env before committing.

## CI/CD secret handling
- CI workflow states no secrets used/deployed (see .github/workflows/ci.yml).
- Use GitHub Secrets for any required credentials.
- Never pass secrets as build args/logs.
- Mask secrets in logs.

## Logging and redaction requirements
- Never log secret values or full connection strings.
- Log only non-sensitive metadata (IP, org id, error codes).
- Use fingerprints/correlation IDs instead of PII where possible.
- Redact in error messages.

## Credential rotation procedure if exposure is confirmed
1. **Contain:** Revoke/rotate affected credentials immediately.
2. **Assess:** Determine scope (commits, logs, deployments).
3. **Remediate:** Rotate all related secrets, update secret stores.
4. **Verify:** Check logs/history, ensure no continued use.
5. **Document:** Record incident per security policy.

## Separation between development, staging, and production credentials
- Use different secrets per environment.
- Never reuse production secrets in dev.
- Restrict access by environment.

## Review checklist for new integrations
- [ ] Secrets stored in secret manager, not code/env tracked
- [ ] Fail-closed if missing
- [ ] No secrets in logs
- [ ] Rotation plan exists
- [ ] Least privilege
- [ ] Reviewed by security