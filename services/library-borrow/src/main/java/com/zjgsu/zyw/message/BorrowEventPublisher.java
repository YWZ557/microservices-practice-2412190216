package com.zjgsu.zyw.message;


import com.zjgsu.zyw.client.BookClient;
import com.zjgsu.zyw.client.UserClient;
import com.zjgsu.zyw.config.MessagingConfig;
import com.zjgsu.zyw.enity.Book;
import com.zjgsu.zyw.exception.BaseException;
import com.zjgsu.zyw.vo.UserVO;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.event.TransactionPhase;
import org.springframework.transaction.event.TransactionalEventListener;
import tools.jackson.databind.json.JsonMapper;

import java.time.Instant;

@Slf4j
@Component
@RequiredArgsConstructor
public class BorrowEventPublisher {

    private final RabbitTemplate rabbit;
    private final JsonMapper json;
    private final BookClient bookClient;
    private final UserClient userClient;

    @TransactionalEventListener(phase = TransactionPhase.AFTER_COMMIT)
    public void publish(BorrowCreated event) {
        try {
            Book book = bookClient.getBookById(event.getBookId()).getData();
            UserVO reader = userClient.getUserById(event.getReaderId()).getData();
            if(book==null||reader==null){
                throw new BaseException();
            }
            event.setBookName(book.getTitle());
            event.setReaderName(reader.getName());

            rabbit.convertAndSend(MessagingConfig.EXCHANGE, MessagingConfig.ROUTING_KEY,
                    json.writeValueAsString(event));
            log.info("发送 {}", event.getEventId());
        } catch (Exception ex) {
            log.error("失败 {}", event.getEventId(), ex);
        }
    }
}
