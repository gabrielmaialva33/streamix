defmodule Streamix.Repo.Migrations.SeedFreeTrialPlan do
  use Ecto.Migration

  # Signup depends on this plan (`Streamix.Billing`), so it exists even where
  # the seeds never run. The other plans come from `priv/repo/seeds.exs`.

  def up do
    execute("""
    INSERT INTO plans (
      name,
      slug,
      description,
      price_cents,
      currency,
      billing_interval,
      trial_days,
      active,
      grants_global_access,
      inserted_at,
      updated_at
    )
    VALUES (
      'Free Trial',
      'free-trial',
      '7 dias grátis para testar o catálogo global',
      0,
      'USD',
      'month',
      7,
      true,
      true,
      date_trunc('second', now()),
      date_trunc('second', now())
    )
    ON CONFLICT (slug) DO UPDATE SET
      active = true,
      grants_global_access = true,
      trial_days = GREATEST(plans.trial_days, 7),
      updated_at = date_trunc('second', now())
    """)

    execute("""
    INSERT INTO plan_features (
      plan_id,
      feature,
      enabled,
      "limit",
      metadata,
      inserted_at,
      updated_at
    )
    SELECT
      p.id,
      feature_data.feature,
      feature_data.enabled,
      feature_data."limit",
      '{}'::jsonb,
      date_trunc('second', now()),
      date_trunc('second', now())
    FROM plans p
    CROSS JOIN (
      VALUES
        ('global_catalog', true, NULL::integer),
        ('max_providers', true, 1),
        ('concurrent_streams', true, 1),
        ('ai_recommendations', false, NULL::integer),
        ('watch_party', false, NULL::integer)
    ) AS feature_data(feature, enabled, "limit")
    WHERE p.slug = 'free-trial'
    ON CONFLICT (plan_id, feature) DO UPDATE SET
      enabled = EXCLUDED.enabled,
      "limit" = EXCLUDED."limit",
      updated_at = date_trunc('second', now())
    """)
  end

  def down do
    execute("DELETE FROM plans WHERE slug = 'free-trial'")
  end
end
