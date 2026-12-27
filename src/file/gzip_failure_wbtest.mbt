///|
#cfg(target="native")
async test "failed streaming compression leaves no truncated archive" {
  @async.with_timeout(3000, () => {
    let dir = @fs.tmpdir(prefix="moontrace-failure")
    defer @fs.remove(dir, recursive=true)
    let files = file_subscriber(dir + "/active", gzip=true)
    let archive = dir + "/test.gz"
    // Reading a directory fails even if opening it succeeded.
    try files.gzip_file(dir, archive) catch {
      _ => ()
    } noraise {
      _ => fail("expected a read failure")
    }
    assert_false(@fs.exists(archive))
    assert_eq(@fs.readdir(dir, include_hidden=true), [])
  })
}

///|
#cfg(target="native")
async test "gzip publication preserves the source and a conflicting archive" {
  @async.with_timeout(3000, () => {
    let dir = @fs.tmpdir(prefix="moontrace-gzip")
    defer @fs.remove(dir, recursive=true)
    let source = dir + "/events.1"
    let archive = source + ".gz"
    let files = file_subscriber(dir + "/events", gzip=true)
    @fs.write_text(source, "raw data")
    @fs.write_text(archive, "keep")
    try files.gzip_file(source, archive) catch {
      _ => ()
    } noraise {
      _ => fail("expected an archive name conflict")
    }
    assert_eq(@fs.read_text(source), "raw data")
    assert_eq(@fs.read_text(archive), "keep")
    assert_eq(@fs.readdir(dir, include_hidden=true, sort=true), [
      "events.1", "events.1.gz",
    ])
  })
}

///|
#cfg(target="native")
async test "cancelling a partial gzip stream cleans up staging without publishing" {
  @async.with_timeout(3000, () => {
    let dir = @fs.tmpdir(prefix="moontrace-cancel")
    defer @fs.remove(dir, recursive=true)
    let archive = dir + "/events.1.gz"
    let (reader, writer) = @io.memory_pipe()
    defer reader.close()
    defer writer.close()
    @async.with_task_group(group => {
      let task = group.spawn(() => publish_gzip(reader, archive))
      // The pipe write completes once the encoder has taken the first chunk.
      // Keep the pipe open so it cannot finish before cancellation.
      writer.write(b"partial")
      assert_false(@fs.exists(archive))
      assert_eq(@fs.readdir(dir, include_hidden=true).length(), 1)
      task.cancel()
      try task.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        error => raise error
      } noraise {
        _ => fail("expected a cancelled encoder")
      }
    })
    assert_eq(@fs.readdir(dir, include_hidden=true), [])
  })
}
