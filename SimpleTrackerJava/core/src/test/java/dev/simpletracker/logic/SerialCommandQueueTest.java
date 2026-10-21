package dev.simpletracker.logic;

import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

class SerialCommandQueueTest {

    private record Harness(SerialCommandQueue queue, List<String> sent) {
    }

    private Harness makeQueue(long timeoutMs) {
        ScheduledExecutorService scheduler = Executors.newSingleThreadScheduledExecutor();
        List<String> sent = new ArrayList<>();
        SerialCommandQueue queue = new SerialCommandQueue(sent::add, timeoutMs, scheduler);
        return new Harness(queue, sent);
    }

    @Test
    void sendsOneAtATimeAndMatchesResponse() throws Exception {
        Harness h = makeQueue(5000);
        CompletableFuture<String> p1 = h.queue.enqueue("A", true);
        CompletableFuture<String> p2 = h.queue.enqueue("B", true);

        assertEquals(List.of("A"), h.sent); // B waits until A completes

        // Wrong-order response is assigned to the front of the queue
        assertEquals("A", h.queue.handleIncomingResponse("respA"));
        assertEquals("respA", p1.get(2, TimeUnit.SECONDS));

        assertEquals(List.of("A", "B"), h.sent);
        assertEquals("B", h.queue.handleIncomingResponse("respB"));
        assertEquals("respB", p2.get(2, TimeUnit.SECONDS));
    }

    @Test
    void resolvesImmediatelyForExpectResponseFalse() throws Exception {
        Harness h = makeQueue(5000);
        CompletableFuture<String> p = h.queue.enqueue("X", false);
        assertEquals("", p.get(2, TimeUnit.SECONDS));
    }

    @Test
    void rejectsOnTimeout() {
        Harness h = makeQueue(200);
        CompletableFuture<String> p = h.queue.enqueue("SLOW", true);
        ExecutionException ex = assertThrows(ExecutionException.class,
                () -> p.get(5, TimeUnit.SECONDS));
        assertTrue(ex.getCause().getMessage().contains("Timeout"));
    }

    @Test
    void failAllRejectsEveryPendingCommand() {
        Harness h = makeQueue(5000);
        CompletableFuture<String> p1 = h.queue.enqueue("A", true);
        CompletableFuture<String> p2 = h.queue.enqueue("B", true);
        h.queue.failAll("serial died");
        ExecutionException ex1 = assertThrows(ExecutionException.class,
                () -> p1.get(2, TimeUnit.SECONDS));
        assertEquals("serial died", ex1.getCause().getMessage());
        assertThrows(ExecutionException.class, () -> p2.get(2, TimeUnit.SECONDS));
        assertNull(h.queue.handleIncomingResponse("late"));
    }

    @Test
    void handleIncomingResponseReturnsNullWhenIdle() {
        Harness h = makeQueue(5000);
        assertNull(h.queue.handleIncomingResponse("stray"));
    }
}