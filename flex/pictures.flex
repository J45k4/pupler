import "resources.flex";
import "transport.flex";

fn has_gallery(name) { return m_eq(name, "inventory_items") || m_eq(name, "recipes"); }
fn has_picture(name) { return m_eq(name, "products") || m_eq(name, "receipts"); }
fn gallery_table(name) { if m_eq(name, "recipes") { return "recipe_images"; } return "inventory_item_images"; }
fn gallery_field(name) { if m_eq(name, "recipes") { return "recipe_id"; } return "inventory_item_id"; }
fn picture_type(type) { return contains_word("image/png image/jpeg image/webp image/gif image/avif", type); }

fn file_info(id) {
	let row = get("files", id);
	if !row { return nothing(); }
	return project_fields(row, "id content_type filename size_bytes created_at");
}

fn image_info(table, raw) {
	let row = record(table, raw);
	j_add(row, "file", file_info(word(raw, 2)));
	return row;
}

fn gallery(name, id) {
	let table = gallery_table(name);
	let rows = scan(table);
	let i = count(rows);
	let out = j_array();
	while i {
		i = i - 1;
		let raw = at(rows, i);
		if word(raw, 1) == id { j_add(out, 0, image_info(table, raw)); }
	}
	return out;
}

fn remove_file(id) {
	if !id || problem { return 0; }
	// Old imports can reference the same file more than once.
	if by_value("products", "picture_file_id", id, 0) || by_value("receipts", "picture_file_id", id, 0) { return 1; }
	if by_value("recipe_images", "file_id", id, 0) || by_value("inventory_item_images", "file_id", id, 0) { return 1; }
	let blob = by_value("attachments", "file_id", id, 0);
	if blob && !remove_row("attachments", blob) { return 0; }
	return remove_row("files", raw_by_id("files", id));
}

fn remove_gallery(name, id) {
	let table = gallery_table(name);
	let rows = scan(table);
	let i = 0;
	while i < count(rows) && !problem {
		let image = at(rows, i);
		if word(image, 1) == id {
			let file = word(image, 2);
			if remove_row(table, image) { remove_file(file); }
		}
		i = i + 1;
	}
	return !problem;
}

fn store_image(type, filename, data, n) {
	if n < 1 { return fail(400, "The image is empty."); }
	if n > 10485760 { return fail(413, "Each picture can be at most 10 MiB."); }
	if !picture_type(type) { return fail(400, "Choose a PNG, JPEG, GIF, WebP or AVIF image."); }
	let row = j_object();
	j_add(row, "content_type", j_text(type));
	j_add(row, "filename", maybe_text(filename));
	j_add(row, "size_bytes", j_number(n));
	j_add(row, "path", j_text(m_cat("flexdb/", token())));
	if !save("files", 0, row) { return 0; }
	let values = attachments_values(query, ident(row), data, n);
	if !values || !flexdb_insert(table("attachments"), values) { return db_error(); }
	put(scans, "attachments", nothing());
	return row;
}

fn upload_pictures(name, raw) {
	if request_csrf && !secure_equal(request_csrf, csrf) { return denied(); }
	let parts = mono_mp_open(web_type, request_bytes, web_length, 32);
	if !parts { return fail(400, "Expected a multipart image upload."); }
	let many = has_gallery(name);
	let file = 0;
	let results = j_array();
	let rc = mono_mp_next(parts);
	while rc == 1 && !problem {
		if !m_eq(mono_mp_name(parts), "file") || !mono_mp_filename(parts) || (file && !many) {
			return fail(400, "Unexpected file field.");
		}
		file = store_image(mono_mp_type(parts), mono_mp_filename(parts), mono_mp_data(parts), mono_mp_size(parts));
		if !file { return 0; }
		if many {
			let row = j_object();
			j_add(row, gallery_field(name), j_number(word(raw, 0)));
			j_add(row, "file_id", j_number(ident(file)));
			if !save(gallery_table(name), 0, row) { return 0; }
			j_add(row, "file", file_info(ident(file)));
			j_add(results, 0, row);
		}
		rc = mono_mp_next(parts);
	}
	if rc < 0 || !file { return fail(400, "Invalid or missing image upload."); }
	if many { status = 201; return results; }
	let row = record(name, raw);
	let old = j_integer(row, "picture_file_id");
	put(row, "picture_file_id", j_number(ident(file)));
	if !save(name, raw, row) { return 0; }
	if old { remove_file(old); }
	let out = project_fields(file, "content_type filename");
	j_add(out, "size", j_number(j_integer(file, "size_bytes")));
	let prop = resource_info(name, "singular");
	j_add(out, m_cat(prop, "_id"), j_number(ident(row)));
	j_add(out, prop, with_references(name, row));
	return out;
}

fn pictures(name, id, label, target, method) {
	let raw = raw_by_id(name, id);
	let row = record(name, raw);
	if !visible(name, row) { return missing(); }
	let read = m_eq(method, "GET") || m_eq(method, "HEAD");
	if !read && !may_edit(name, row) { return denied(); }
	let file_id = 0;
	if has_gallery(name) && m_eq(label, "pictures") {
		if !target {
			if read { return gallery(name, id); }
			if m_eq(method, "POST") { return upload_pictures(name, raw); }
			return method_error();
		}
		let table = gallery_table(name);
		let image = raw_by_id(table, m_number(j_value(target)));
		if !image || word(image, 1) != id { return missing(); }
		file_id = word(image, 2);
		if m_eq(method, "DELETE") { remove_row(table, image); }
	} else if has_picture(name) && m_eq(label, "picture") && !target {
		file_id = j_integer(row, "picture_file_id");
		if m_eq(method, "POST") { return upload_pictures(name, raw); }
		if m_eq(method, "DELETE") {
			put(row, "picture_file_id", nothing());
			if !save(name, raw, row) { return 0; }
		}
	} else { return missing(); }
	if read {
		let file = get("files", file_id);
		if !file { return missing(); }
		return j_new(7, file);
	}
	if !m_eq(method, "DELETE") { return method_error(); }
	if file_id { remove_file(file_id); }
	if problem { return 0; }
	status = 204;
	return nothing();
}

fn picture_reply(fd, file) {
	let blob = by_value("attachments", "file_id", ident(file), 0);
	if !blob { return error_reply(fd, 404, "Picture not found."); }
	let type = field(file, "content_type");
	let headers = "Content-Disposition: inline\r\nContent-Security-Policy: sandbox\r\n";
	if !picture_type(type) {
		type = "application/octet-stream";
		headers = "Content-Disposition: attachment\r\nContent-Security-Policy: sandbox\r\n";
	}
	let bytes = attachments_data_bytes(blob);
	let reader = flexdb_blob_reader_sequential(attachments_data_value(blob));
	if !reader { return error_reply(fd, 500, "Could not read the image."); }
	let ok = reply_headers(fd, 200, type, bytes, headers);
	let buffer = m_take(65536);
	let remaining = bytes;
	while ok && remaining && !m_eq(web_method, "HEAD") {
		let n = flexdb_blob_reader_read(reader, buffer, 65536);
		if n <= 0 { ok = 0; }
		else { ok = m_send(fd, buffer, n); remaining = remaining - n; }
	}
	flexdb_blob_reader_close(reader);
	return ok;
}
