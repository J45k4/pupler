import "collections.flex";

fn image_signature(data, size, type) {
	if m_eq(type, "image/png") {
		return size >= 8 && load8(data) == 137 && m_eq(m_slice(data + 1, 4), "PNG\r") && load8(data + 5) == 10 && load8(data + 6) == 26 && load8(data + 7) == 10;
	}
	if m_eq(type, "image/jpeg") { return size >= 3 && load8(data) == 255 && load8(data + 1) == 216 && load8(data + 2) == 255; }
	if m_eq(type, "image/gif") { return size >= 6 && contains_word("GIF89a GIF87a", m_slice(data, 6)); }
	if m_eq(type, "image/webp") { return size >= 12 && m_eq(m_slice(data, 4), "RIFF") && m_eq(m_slice(data + 8, 4), "WEBP"); }
	if m_eq(type, "image/avif") && size >= 12 && m_eq(m_slice(data + 4, 4), "ftyp") {
		let i = 8;
		while i <= 28 && i + 4 <= size {
			if contains_word("avif avis", m_slice(data + i, 4)) { return 1; }
			i = i + 4;
		}
	}
	return 0;
}

fn discard_uploads(grant_id) {
	let rows = scan("mcp_uploads");
	let now = now_iso();
	let i = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if (grant_id && m_eq(word(raw, 1), grant_id)) || !word(raw, 1) || compare(word(raw, 5), now) <= 0 {
			if word(raw, 6) && !word(raw, 8) { remove_file(m_number(word(raw, 6))); }
			remove_row("mcp_uploads", raw);
		}
		i = i + 1;
	}
	return !problem;
}

fn prepare_image(args) {
	if !discard_uploads(0) { return 0; }
	let rows = scan("mcp_uploads");
	let grant = field(mcp_grant, "id");
	let i = 0;
	let pending = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if m_eq(word(raw, 1), grant) && !word(raw, 8) { pending = pending + 1; }
		i = i + 1;
	}
	if pending >= 20 { return fail(429, "Finish pending uploads or wait for them to expire."); }
	let secret = token();
	let id = token();
	let row = project_fields(args, "filename content_type");
	j_add(row, "id", j_text(id));
	j_add(row, "grant_id", j_text(grant));
	j_add(row, "token_hash", j_text(digest(secret)));
	j_add(row, "expires_at", j_text(oauth_expiry(900000)));
	j_add(row, "consumed", boolean(0));
	if !save("mcp_uploads", 0, row) { return 0; }
	let out = project_fields(row, "content_type expires_at");
	j_add(out, "image_id", j_text(id));
	j_add(out, "upload_url", j_text(m_cat(mcp_resource(), m_cat("/uploads/", secret))));
	j_add(out, "method", j_text("PUT"));
	j_add(out, "max_bytes", j_number(10485760));
	j_add(out, "instructions", j_text("PUT the original file bytes to this secret one-use URL, then use image_id in create_receipt or replace_receipt_image."));
	return out;
}

fn accept_image() {
	if !m_eq(web_method, "PUT") { return method_error(); }
	let secret = web_path + m_len("/mcp/uploads/");
	if !url_token(secret) { return fail(401, "Invalid upload link."); }
	let raw = by_value("mcp_uploads", "token_hash", digest(secret), 1);
	let row = record("mcp_uploads", raw);
	let grant = access_grant(field(row, "grant_id"));
	let can_write = policy_can(scope_mask(field(grant, "scope")), scope_bit("receipts:write"), 0);
	if !policy_upload(oauth_valid(row), grant, can_write, truth(row, "consumed"), m_len(field(row, "path"))) {
		return fail(401, "Invalid or expired upload link.");
	}
	if web_length > 10485760 { return fail(413, "Each picture can be at most 10 MiB."); }
	let type = field(row, "content_type");
	if !image_signature(web_body, web_length, type) { return fail(400, "Image bytes do not match the declared type."); }
	let file = store_image(type, field(row, "filename"), web_body, web_length);
	if !file { return 0; }
	// In the native store paths on pending uploads refer to internal file IDs.
	put(row, "path", j_text(field(file, "id")));
	put(row, "size_bytes", j_number(web_length));
	if !save("mcp_uploads", raw, row) { return 0; }
	let out = project_fields(row, "size_bytes");
	j_add(out, "image_id", j_text(field(row, "id")));
	return out;
}

fn pending_image(id, claim) {
	let raw = by_value("mcp_uploads", "id", id, 1);
	let row = record("mcp_uploads", raw);
	if !policy_pending_image(oauth_valid(row), m_eq(field(row, "grant_id"), field(mcp_grant, "id")), truth(row, "consumed"), m_len(field(row, "path"))) {
		return fail(404, "Use an uploaded, unused image from this connection.");
	}
	let file = get("files", m_number(field(row, "path")));
	if !file { return missing(); }
	if claim {
		put(row, "consumed", boolean(1));
		put(row, "path", nothing());
		if !save("mcp_uploads", raw, row) { return 0; }
	}
	return file;
}

fn attach_image(id, image) {
	let raw = raw_by_id("receipts", id);
	let row = record("receipts", raw);
	if !row { return missing(); }
	let file = pending_image(image, 1);
	if !file { return 0; }
	let previous = j_integer(row, "picture_file_id");
	put(row, "picture_file_id", j_number(ident(file)));
	if !save("receipts", raw, row) { return 0; }
	if previous { remove_file(previous); }
	let out = j_object();
	j_add(out, "receipt_id", j_number(id));
	j_add(out, "image_attached", boolean(1));
	return out;
}

// Encode whole triples so the last chunk alone has Base64 padding. Keep the
// image separate from the JSON buffers, which are limited to eight MiB.
fn mcp_image(file) {
	if !file { return missing(); }
	let raw = by_value("attachments", "file_id", ident(file), 0);
	if !raw || !picture_type(field(file, "content_type")) { return missing(); }
	let size = attachments_data_bytes(raw);
	if size < 1 || size > 10485760 { return fail(413, "Image exceeds MCP size limit."); }
	let reader = flexdb_blob_reader_sequential(attachments_data_value(raw));
	if !reader { return fail(500, "Could not read the image."); }
	let text = m_take((size + 2) / 3 * 4 + 1);
	let chunk = m_take(49152);
	let offset = 0;
	let n = 0;
	while offset < size && !problem {
		let read = flexdb_blob_reader_read(reader, chunk + n, 49152 - n);
		if read <= 0 { fail(500, "Could not read the image."); }
		else {
			n = n + read;
			if n == 49152 || n + offset == size {
				if !ffi_call(auth_sodium_fn("sodium_bin2base64"), text + offset / 3 * 4, (n + 2) / 3 * 4 + 1, chunk, n, 1, 0) { fail(500, "Could not encode the image."); }
				offset = offset + n;
				n = 0;
			}
		}
	}
	flexdb_blob_reader_close(reader);
	let payload = j_object();
	j_add(payload, "type", j_text("image"));
	j_add(payload, "mimeType", j_text(field(file, "content_type")));
	j_add(payload, "data", j_text(text));
	return j_new(7, payload);
}
