# Cross-thread logging

Calling Godot `print`, `push_warning`, or `push_error` from a worker thread can race with engine teardown, reorder output, or allocate Godot strings off the main thread.

`gdzig.extension.thread_log` queues records from background threads and flushes them on the main thread in FIFO order. The queue has a fixed capacity and does not allocate on the logging path. When the queue is full, the oldest record is dropped and the writer is not blocked.

```zig
gdzig.extension.thread_log.markMainThread();
gdzig.extension.thread_log.info("chunk loaded: {d}", .{chunk_id});

// Call from the main thread.
_ = gdzig.extension.thread_log.flush();
```

Messages longer than the stored limit are truncated on a UTF-8 character boundary. `droppedCount` reports how many oldest records were discarded because the queue was full.

`stdLogFn` can be installed as `std.Options.logFn` so standard library logs use the same bridge.
