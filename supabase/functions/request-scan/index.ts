import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, x-renewio-signature, x-renewio-job-id",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

const DAILY_QUOTA = 20;
const GLOBAL_HOURLY = 30;
const GLOBAL_DAILY = 100;
const POLICY = "v1";
const BUNDLE = "1.0.0";
const FAIL_COOLDOWN_MS = 10 * 60_000;
const ALLOWED_POLICIES = new Set(["v1"]);

const OWNER_RE = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$/;
const REPO_RE = /^[A-Za-z0-9._-]{1,100}$/;
const TAG_RE = /^[A-Za-z0-9._/@+-]{1,128}$/;
const COMMIT_RE = /^[a-f0-9]{7,40}$/i;
const ASSET_ID_RE = /^[0-9]{1,20}$/;

type JobRow = {
  id: string;
  status: string;
  updated_at?: string;
  completed_at?: string | null;
  [key: string]: unknown;
};

type DispatchInputs = {
  owner: string;
  repo: string;
  tag: string;
  commit: string | null;
  assetId: string | null;
  ipaSha: string;
  policyVersion: string;
  publishedAt: string | null;
};

type GitHubRelease = {
  published_at: string | null;
  asset_id: string | null;
  asset_name: string | null;
};

async function verifyPublicRelease(
  owner: string,
  repo: string,
  tag: string,
  preferredAssetId: string | null,
): Promise<{ ok: true; release: GitHubRelease } | { ok: false; error: string }> {
  const url = `https://api.github.com/repos/${owner}/${repo}/releases/tags/${encodeURIComponent(tag)}`;
  const headers: Record<string, string> = {
    Accept: "application/vnd.github+json",
    "User-Agent": "Renewio-request-scan",
  };
  const token = Deno.env.get("GITHUB_DISPATCH_TOKEN");
  if (token) headers.Authorization = `Bearer ${token}`;

  let resp: Response;
  try {
    resp = await fetch(url, { headers });
  } catch {
    return { ok: false, error: "github_unreachable" };
  }

  if (resp.status === 404) return { ok: false, error: "release_not_found" };
  if (!resp.ok) return { ok: false, error: "github_release_lookup_failed" };

  let body: {
    published_at?: string | null;
    assets?: Array<{ id?: number; name?: string }>;
  };
  try {
    body = await resp.json();
  } catch {
    return { ok: false, error: "github_release_invalid" };
  }

  const assets = Array.isArray(body.assets) ? body.assets : [];
  let chosen = preferredAssetId
    ? assets.find((a) => String(a.id) === preferredAssetId)
    : undefined;
  if (!chosen) {
    const ipas = assets.filter((a) => String(a.name || "").toLowerCase().endsWith(".ipa"));
    const unsigned = ipas.filter((a) => String(a.name || "").toLowerCase().includes("unsigned"));
    chosen = (unsigned[0] || ipas[0]) as { id?: number; name?: string } | undefined;
  }
  if (!chosen) return { ok: false, error: "release_missing_ipa" };

  return {
    ok: true,
    release: {
      published_at: body.published_at ? String(body.published_at) : null,
      asset_id: chosen.id != null ? String(chosen.id) : null,
      asset_name: chosen.name ? String(chosen.name) : null,
    },
  };
}

async function resetTerminalJob(
  admin: SupabaseClient,
  jobId: string,
  userId: string,
): Promise<JobRow | null> {
  const { data, error } = await admin
    .from("scan_jobs")
    .update({
      status: "queued",
      error: null,
      completed_at: null,
      gha_run_id: null,
      requested_by: userId,
      updated_at: new Date().toISOString(),
    })
    .eq("id", jobId)
    .select("id, status, updated_at, completed_at")
    .single();
  if (error || !data) return null;
  return data as JobRow;
}

function canResetFailedJob(job: JobRow): boolean {
  const stamp = job.completed_at || job.updated_at;
  if (!stamp) return true;
  const age = Date.now() - new Date(String(stamp)).getTime();
  return Number.isFinite(age) && age >= FAIL_COOLDOWN_MS;
}

async function dispatchScan(
  admin: SupabaseClient,
  jobId: string,
  userId: string,
  supabaseUrl: string,
  inputs: DispatchInputs,
): Promise<Response | null> {
  const ghToken = Deno.env.get("GITHUB_DISPATCH_TOKEN");
  const ghRepo = Deno.env.get("SCANNER_GITHUB_REPO"); // owner/repo
  const callbackUrl = `${supabaseUrl}/functions/v1/submit-report`;

  if (!ghToken || !ghRepo) {
    await admin.from("audit_events").insert({
      actor_user_id: userId,
      event_type: "scan_queued_no_dispatch",
      payload: { job_id: jobId, reason: "missing GITHUB_DISPATCH_TOKEN or SCANNER_GITHUB_REPO" },
    });
    return null;
  }

  try {
    const resp = await fetch(
      `https://api.github.com/repos/${ghRepo}/actions/workflows/scan-release.yml/dispatches`,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${ghToken}`,
          Accept: "application/vnd.github+json",
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          ref: "main",
          inputs: {
            job_id: jobId,
            github_owner: inputs.owner,
            github_repo: inputs.repo,
            release_tag: inputs.tag,
            source_commit: inputs.commit || "",
            asset_id: inputs.assetId || "",
            expected_sha256: inputs.ipaSha,
            policy_version: inputs.policyVersion,
            callback_url: callbackUrl,
            // Age policy uses GitHub API published_at inside the workflow.
            published_at: "",
          },
        }),
      },
    );
    if (!resp.ok) {
      console.error("gha_dispatch_failed", jobId, resp.status);
      await admin.from("scan_jobs").update({
        status: "failed",
        error: "gha_dispatch_failed",
        updated_at: new Date().toISOString(),
        completed_at: new Date().toISOString(),
      }).eq("id", jobId);
      return json({ error: "gha_dispatch_failed" }, 502);
    }
    await admin.from("scan_jobs").update({
      status: "scanning",
      updated_at: new Date().toISOString(),
    }).eq("id", jobId);
  } catch (e) {
    console.error("gha_dispatch_exception", jobId, String(e));
    await admin.from("scan_jobs").update({
      status: "failed",
      error: "gha_dispatch_failed",
      updated_at: new Date().toISOString(),
      completed_at: new Date().toISOString(),
    }).eq("id", jobId);
    return json({ error: "gha_dispatch_failed" }, 502);
  }

  return null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const authHeader = req.headers.get("Authorization");
  if (!authHeader) return json({ error: "unauthorized" }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const userSb = createClient(supabaseUrl, anon, {
    global: { headers: { Authorization: authHeader } },
  });
  const admin = createClient(supabaseUrl, serviceKey);

  const { data: userData, error: userErr } = await userSb.auth.getUser();
  if (userErr || !userData.user) return json({ error: "unauthorized" }, 401);
  const userId = userData.user.id;

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }

  const ipaSha = String(body.ipa_sha256 || "").toLowerCase();
  const owner = String(body.github_owner || "");
  const repo = String(body.github_repo || "");
  const tag = String(body.release_tag || "");
  const commitRaw = body.source_commit != null ? String(body.source_commit).trim() : "";
  const assetIdRaw = body.asset_id != null ? String(body.asset_id).trim() : "";
  const policyVersion = String(body.policy_version || POLICY);

  if (!/^[a-f0-9]{64}$/.test(ipaSha)) {
    return json({ error: "invalid_artifact_identity" }, 400);
  }
  if (!OWNER_RE.test(owner) || !REPO_RE.test(repo) || repo === "." || repo === "..") {
    return json({ error: "invalid_artifact_identity" }, 400);
  }
  if (!TAG_RE.test(tag) || tag.includes("..")) {
    return json({ error: "invalid_artifact_identity" }, 400);
  }
  if (commitRaw && !COMMIT_RE.test(commitRaw)) {
    return json({ error: "invalid_artifact_identity" }, 400);
  }
  if (assetIdRaw && !ASSET_ID_RE.test(assetIdRaw)) {
    return json({ error: "invalid_artifact_identity" }, 400);
  }
  if (!ALLOWED_POLICIES.has(policyVersion)) {
    return json({ error: "invalid_policy_version" }, 400);
  }

  const commit = commitRaw || null;
  const preferredAssetId = assetIdRaw || null;

  // Verify public GitHub release exists and has an IPA before spending quota/GHA.
  const verified = await verifyPublicRelease(owner, repo, tag, preferredAssetId);
  if (!verified.ok) {
    return json({ error: verified.error }, 400);
  }

  // Atomic per-user + global caps
  const { data: quotaResult, error: quotaErr } = await admin.rpc("consume_scan_quota", {
    p_user_id: userId,
    p_user_limit: DAILY_QUOTA,
    p_global_hourly_limit: GLOBAL_HOURLY,
    p_global_daily_limit: GLOBAL_DAILY,
  });
  if (quotaErr) {
    console.error("quota_rpc_failed", quotaErr.message);
    return json({ error: "quota_check_failed" }, 500);
  }
  const quota = quotaResult as { ok?: boolean; error?: string; limit?: number } | null;
  if (!quota?.ok) {
    const code = quota?.error || "daily_quota_exceeded";
    const status = code.startsWith("global_") || code === "daily_quota_exceeded" ? 429 : 400;
    return json({ error: code, limit: quota?.limit }, status);
  }

  const publishedAt = verified.release.published_at;
  const assetId = preferredAssetId || verified.release.asset_id;
  const assetName = verified.release.asset_name;

  // Upsert repo / release / artifact
  const { data: repoRow, error: repoErr } = await admin
    .from("repos")
    .upsert(
      { owner, name: repo, canonical_url: `https://github.com/${owner}/${repo}` },
      { onConflict: "owner,name" },
    )
    .select("*")
    .single();
  if (repoErr) return json({ error: "repo_upsert_failed" }, 500);

  const { data: releaseRow, error: relErr } = await admin
    .from("releases")
    .upsert(
      {
        repo_id: repoRow.id,
        tag,
        commit_sha: commit,
        published_at: publishedAt,
        asset_id: assetId,
        asset_name: assetName,
      },
      { onConflict: "repo_id,tag,asset_id" },
    )
    .select("*")
    .single();
  if (relErr) return json({ error: "release_upsert_failed" }, 500);

  await admin.from("artifacts").upsert({ ipa_sha256: ipaSha, release_id: releaseRow.id });

  const dedupeKey = `${ipaSha}|${policyVersion}|${BUNDLE}`;
  const dispatchInputs: DispatchInputs = {
    owner,
    repo,
    tag,
    commit,
    assetId,
    ipaSha,
    policyVersion,
    publishedAt,
  };

  // Existing valid report?
  const { data: existingReport } = await admin
    .from("security_reports")
    .select("*")
    .eq("artifact_id", ipaSha)
    .eq("policy_version", policyVersion)
    .is("revoked_at", null)
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (existingReport && (!existingReport.expires_at || new Date(existingReport.expires_at) > new Date())) {
    await admin.from("audit_events").insert({
      actor_user_id: userId,
      event_type: "scan_cache_hit",
      payload: { ipa_sha256: ipaSha, report_id: existingReport.id },
    });
    return json({
      job_id: existingReport.job_id,
      status: "succeeded",
      scan_status: "succeeded",
      assessment_status: existingReport.assessment_status,
      report_id: existingReport.id,
      report: existingReport.report_json,
    });
  }

  // In-flight job?
  const { data: inflight } = await admin
    .from("scan_jobs")
    .select("id, status")
    .eq("dedupe_key", dedupeKey)
    .in("status", ["queued", "scanning"])
    .maybeSingle();

  if (inflight) {
    return json({
      job_id: inflight.id,
      status: inflight.status,
      scan_status: inflight.status,
      assessment_status: null,
      report_id: null,
    });
  }

  const { data: existingJob } = await admin
    .from("scan_jobs")
    .select("id, status, updated_at, completed_at")
    .eq("dedupe_key", dedupeKey)
    .maybeSingle();

  let job: JobRow | null = null;

  // Never reset succeeded jobs when a valid report path already handled above.
  // Only allow failed/timed_out reset after cooldown.
  if (existingJob && (existingJob.status === "failed" || existingJob.status === "timed_out")) {
    if (!canResetFailedJob(existingJob as JobRow)) {
      return json({ error: "scan_cooldown", retry_after_seconds: 600 }, 429);
    }
    job = await resetTerminalJob(admin, existingJob.id, userId);
    if (!job) return json({ error: "job_reset_failed" }, 500);
  } else if (!existingJob) {
    const { data: inserted, error: jobErr } = await admin
      .from("scan_jobs")
      .insert({
        artifact_id: ipaSha,
        policy_version: policyVersion,
        scanner_bundle_version: BUNDLE,
        status: "queued",
        dedupe_key: dedupeKey,
        requested_by: userId,
      })
      .select("id, status, updated_at, completed_at")
      .single();

    if (jobErr) {
      const { data: raced } = await admin
        .from("scan_jobs")
        .select("id, status, updated_at, completed_at")
        .eq("dedupe_key", dedupeKey)
        .maybeSingle();
      if (!raced) return json({ error: "job_create_failed" }, 500);

      if (raced.status === "queued" || raced.status === "scanning") {
        return json({
          job_id: raced.id,
          status: raced.status,
          scan_status: raced.status,
          assessment_status: null,
          report_id: null,
        });
      }

      if (raced.status === "failed" || raced.status === "timed_out") {
        if (!canResetFailedJob(raced as JobRow)) {
          return json({ error: "scan_cooldown", retry_after_seconds: 600 }, 429);
        }
        job = await resetTerminalJob(admin, raced.id, userId);
        if (!job) return json({ error: "job_reset_failed" }, 500);
      } else {
        return json({ error: "job_create_failed" }, 500);
      }
    } else {
      job = inserted as JobRow;
    }
  } else {
    return json({
      job_id: existingJob.id,
      status: existingJob.status,
      scan_status: existingJob.status,
      assessment_status: null,
      report_id: null,
    });
  }

  if (!job) return json({ error: "job_create_failed" }, 500);

  const dispatchFail = await dispatchScan(admin, job.id, userId, supabaseUrl, dispatchInputs);
  if (dispatchFail) return dispatchFail;

  const ghToken = Deno.env.get("GITHUB_DISPATCH_TOKEN");
  const ghRepo = Deno.env.get("SCANNER_GITHUB_REPO");

  await admin.from("audit_events").insert({
    actor_user_id: userId,
    event_type: "scan_requested",
    payload: { job_id: job.id, ipa_sha256: ipaSha },
  });

  return json({
    job_id: job.id,
    status: ghToken && ghRepo ? "scanning" : "queued",
    scan_status: ghToken && ghRepo ? "scanning" : "queued",
    assessment_status: null,
    report_id: null,
  });
});
