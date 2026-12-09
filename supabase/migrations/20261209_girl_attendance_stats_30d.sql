BEGIN;

CREATE OR REPLACE VIEW public.v_girl_attendance_stats_30d
WITH (security_invoker = true) AS
WITH online_stats AS (
    SELECT girl_id, SUM(duration_seconds) AS online_seconds
    FROM public.girl_work_sessions
    WHERE session_type = 'online'
      AND ended_at BETWEEN NOW() - INTERVAL '30 days' AND NOW()
    GROUP BY girl_id
),
order_stats AS (
    SELECT
        girl_id,
        COUNT(*) AS order_count,
        SUM(normalized_duration_seconds) AS order_duration_seconds,
        ROUND(100.0 * COUNT(*) FILTER (WHERE add_time_minutes > 0) / COUNT(*), 1) AS extension_rate
    FROM public.v_order_normalized_sessions
    WHERE completed_at BETWEEN NOW() - INTERVAL '30 days' AND NOW()
    GROUP BY girl_id
),
arrived_cancel_stats AS (
    SELECT o.girl_id, COUNT(*) AS arrived_cancelled_count
    FROM public.order_cancellations oc
    JOIN public.orders o ON o.id = oc.order_id
    WHERE oc.cancelled_at BETWEEN NOW() - INTERVAL '30 days' AND NOW()
      AND oc.previous_status IN ('arrived', 'in_service')
    GROUP BY o.girl_id
),
recent_clients AS (
    SELECT DISTINCT girl_id, user_id
    FROM public.orders
    WHERE status = 'completed'
      AND completed_at BETWEEN NOW() - INTERVAL '30 days' AND NOW()
      AND girl_id IS NOT NULL
      AND user_id IS NOT NULL
),
client_history AS (
    SELECT rc.girl_id, rc.user_id, COUNT(*) AS completed_count
    FROM recent_clients rc
    JOIN public.orders o USING (girl_id, user_id)
    WHERE o.status = 'completed'
    GROUP BY rc.girl_id, rc.user_id
),
repeat_client_stats AS (
    SELECT girl_id, ROUND(100.0 * COUNT(*) FILTER (WHERE completed_count >= 2) / COUNT(*), 1) AS repeat_client_rate
    FROM client_history
    GROUP BY girl_id
),
favorite_stats AS (
    SELECT girl_id, SUM(CASE WHEN is_active THEN 1 ELSE -1 END) AS favorite_growth_count
    FROM public.user_favorites
    WHERE last_action_at BETWEEN NOW() - INTERVAL '30 days' AND NOW()
    GROUP BY girl_id
),
stats AS (
    SELECT
        g.id AS girl_id,
        g.girl_number,
        g.name,
        g.avatar_url,
        g.city_id,
        COALESCE(os.online_seconds, 0) AS online_seconds,
        COALESCE(ords.order_count, 0) AS order_count,
        COALESCE(ords.order_duration_seconds, 0) AS order_duration_seconds,
        COALESCE(ROUND(100 * ords.order_duration_seconds::NUMERIC / NULLIF(os.online_seconds, 0), 2), 0) AS booking_rate_percent,
        COALESCE(ords.extension_rate, 0) AS extension_rate,
        COALESCE(rpts.repeat_client_rate, 0) AS repeat_client_rate,
        COALESCE(favs.favorite_growth_count, 0) AS favorite_growth_count,
        COALESCE(ROUND(
            100 * acs.arrived_cancelled_count::NUMERIC /
            NULLIF(COALESCE(ords.order_count, 0) + acs.arrived_cancelled_count, 0), 1
        ), 0) AS cancellation_rate
    FROM public.girls g
    LEFT JOIN online_stats os ON os.girl_id = g.id
    LEFT JOIN order_stats ords ON ords.girl_id = g.id
    LEFT JOIN arrived_cancel_stats acs ON acs.girl_id = g.id
    LEFT JOIN repeat_client_stats rpts ON rpts.girl_id = g.id
    LEFT JOIN favorite_stats favs ON favs.girl_id = g.id
    WHERE g.is_verified = true AND g.is_blocked = false
),
scored_stats AS (
    SELECT *,
        CASE
            WHEN online_seconds < 36000 OR order_count < 2 THEN 0
            ELSE ROUND(
                0.40 * CASE WHEN booking_rate_percent >= 40 THEN 100 WHEN booking_rate_percent >= 30 THEN 80
                            WHEN booking_rate_percent >= 20 THEN 60 WHEN booking_rate_percent >= 10 THEN 40 ELSE 20 END +
                0.30 * CASE WHEN extension_rate >= 30 THEN 100 WHEN extension_rate >= 20 THEN 80
                            WHEN extension_rate >= 15 THEN 60 WHEN extension_rate >= 10 THEN 40
                            WHEN extension_rate >= 5 THEN 20 ELSE 0 END +
                0.15 * CASE WHEN repeat_client_rate >= 25 THEN 100 WHEN repeat_client_rate >= 20 THEN 80
                            WHEN repeat_client_rate >= 15 THEN 60 WHEN repeat_client_rate >= 10 THEN 40
                            WHEN repeat_client_rate >= 5 THEN 20 ELSE 0 END +
                0.10 * CASE WHEN cancellation_rate = 0 THEN 100 WHEN cancellation_rate <= 5 THEN 80
                            WHEN cancellation_rate <= 10 THEN 50 WHEN cancellation_rate <= 20 THEN 20 ELSE 0 END +
                0.05 * CASE WHEN favorite_growth_count > 10 THEN 100 WHEN favorite_growth_count >= 6 THEN 80
                            WHEN favorite_growth_count >= 1 THEN 60 WHEN favorite_growth_count >= -4 THEN 40 ELSE 20 END,
                0
            )
        END::SMALLINT AS performance_index
    FROM stats
)
SELECT
    girl_id,
    girl_number,
    name,
    avatar_url,
    city_id,
    online_seconds,
    order_count,
    order_duration_seconds,
    booking_rate_percent,
    extension_rate,
    performance_index,
    CASE
        WHEN online_seconds < 36000 OR order_count < 2 THEN 'insufficient_data'
        WHEN performance_index >= 85 THEN 'excellent'
        WHEN performance_index >= 70 THEN 'good'
        WHEN performance_index >= 55 THEN 'average'
        WHEN performance_index >= 40 THEN 'poor'
        ELSE 'very_poor'
    END AS performance_rating
FROM scored_stats;

REVOKE ALL ON public.v_girl_attendance_stats_30d FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.v_girl_attendance_stats_30d TO service_role;

COMMIT;
