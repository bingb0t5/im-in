-- Limit non-host access to approved, unhidden gallery images.
CREATE OR REPLACE FUNCTION public.list_event_gallery_for_view(p_slug text, p_access_code text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS TABLE(id uuid, event_id uuid, storage_bucket text, storage_path text, original_file_name text, content_type text, file_size_bytes integer, width integer, height integer, sort_order integer, public_visibility_status text, public_moderation_reasons text[], public_moderation_confidence numeric, public_moderated_at timestamp with time zone, public_hidden_at timestamp with time zone, public_hidden_reason text, review_requested_at timestamp with time zone, report_count integer, is_public_preview_visible boolean, can_report boolean, created_at timestamp with time zone, updated_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_event RECORD;
    v_visibility TEXT;
    v_gallery_visibility TEXT;
    v_can_view_full BOOLEAN := false;
    v_host_viewer BOOLEAN := false;
    v_can_view_metadata BOOLEAN := false;
BEGIN
    SELECT *
    INTO v_event
    FROM public.get_event_for_view(p_slug, p_access_code, p_session_token)
    LIMIT 1;

    IF NOT FOUND OR v_event.id IS NULL THEN
        RETURN;
    END IF;

    SELECT
        COALESCE(e.visibility, CASE WHEN e.is_public THEN 'public' ELSE 'private' END),
        COALESCE(e.gallery_visibility, 'private_only')
    INTO
        v_visibility,
        v_gallery_visibility
    FROM public.events e
    WHERE e.id = v_event.id;

    v_can_view_full := COALESCE(v_event.can_view_full_details, false);
    v_host_viewer := auth.uid() IS NOT NULL AND public.is_event_host(v_event.id, auth.uid());

    -- Preserve the public event response and keep other galleries' metadata host-only.
    v_can_view_metadata := v_host_viewer OR v_visibility = 'public';

    RETURN QUERY
    SELECT
        img.id,
        img.event_id,
        CASE WHEN v_can_view_metadata THEN img.storage_bucket END,
        CASE WHEN v_can_view_metadata THEN img.storage_path END,
        CASE WHEN v_can_view_metadata THEN img.original_file_name END,
        img.content_type,
        img.file_size_bytes,
        img.width,
        img.height,
        img.sort_order,
        img.public_visibility_status,
        CASE WHEN v_can_view_metadata THEN img.public_moderation_reasons END,
        CASE WHEN v_can_view_metadata THEN img.public_moderation_confidence END,
        CASE WHEN v_can_view_metadata THEN img.public_moderated_at END,
        CASE WHEN v_can_view_metadata THEN img.public_hidden_at END,
        CASE WHEN v_can_view_metadata THEN img.public_hidden_reason END,
        CASE WHEN v_can_view_metadata THEN img.review_requested_at END,
        CASE WHEN v_can_view_metadata THEN img.report_count END,
        (
            v_visibility <> 'private'
            AND v_gallery_visibility = 'public_preview'
            AND img.public_visibility_status = 'approved'
            AND img.public_hidden_at IS NULL
        ) AS is_public_preview_visible,
        (
            auth.uid() IS NOT NULL
            AND NOT v_host_viewer
            AND v_visibility <> 'private'
            AND v_gallery_visibility = 'public_preview'
            AND img.public_visibility_status = 'approved'
            AND img.public_hidden_at IS NULL
        ) AS can_report,
        img.created_at,
        img.updated_at
    FROM public.event_gallery_images img
    WHERE img.event_id = v_event.id
      AND (
          v_host_viewer
          OR (
              img.public_visibility_status = 'approved'
              AND img.public_hidden_at IS NULL
              AND (
                  (v_visibility <> 'public' AND v_can_view_full)
                  OR (v_visibility <> 'private' AND v_gallery_visibility = 'public_preview')
              )
          )
      )
    ORDER BY img.sort_order ASC, img.created_at ASC;
END;
$function$;
