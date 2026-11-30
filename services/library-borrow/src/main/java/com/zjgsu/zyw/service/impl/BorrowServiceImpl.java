package com.zjgsu.zyw.service.impl;

import cn.hutool.core.util.RandomUtil;
import com.github.pagehelper.Page;
import com.github.pagehelper.PageHelper;
import com.zjgsu.zyw.client.BookClient;
import com.zjgsu.zyw.client.UserClient;
import com.zjgsu.zyw.constant.BookStatusConstant;
import com.zjgsu.zyw.constant.BorrowStatusConstant;
import com.zjgsu.zyw.constant.UserConstant;
import com.zjgsu.zyw.context.BaseContext;
import com.zjgsu.zyw.dto.BorrowPageDTO;
import com.zjgsu.zyw.dto.BorrowRecordDTO;
import com.zjgsu.zyw.enity.Book;
import com.zjgsu.zyw.enity.BorrowRecord;
import com.zjgsu.zyw.enity.User;
import com.zjgsu.zyw.exception.BaseException;
import com.zjgsu.zyw.mapper.BorrowMapper;
import com.zjgsu.zyw.message.BorrowCreated;
import com.zjgsu.zyw.message.BorrowMessage;
import com.zjgsu.zyw.result.PageResult;
import com.zjgsu.zyw.result.Result;
import com.zjgsu.zyw.service.BorrowService;
import com.zjgsu.zyw.vo.BorrowRecordVO;
import com.zjgsu.zyw.vo.UserVO;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.BeanUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.cloud.client.ServiceInstance;
import org.springframework.cloud.client.discovery.DiscoveryClient;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.core.ParameterizedTypeReference;
import org.springframework.http.HttpMethod;
import org.springframework.http.ResponseEntity;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.client.RestTemplate;


import java.time.Instant;
import java.time.LocalDate;
import java.util.List;
import java.util.Map;
import java.util.UUID;


@Service
@Slf4j
public class BorrowServiceImpl implements BorrowService {

    @Autowired
    private BorrowMapper borrowMapper;
    @Autowired
    private BookClient bookClient;
    @Autowired
    private UserClient userClient;
    @Autowired
    private DiscoveryClient discoveryClient;
    @Autowired
    private RestTemplate restTemplate;
    @Autowired
    private ApplicationEventPublisher events;


    public List<BorrowRecordVO> getBorrowRecordById(Integer id) {
        BorrowRecordVO borrowRecordVO = BorrowRecordVO.builder()
                .readerId(id)
                .build();
        List<BorrowRecordVO> records = borrowMapper.getBorrowRecord(borrowRecordVO);
        fillUserAndBook(records);
        return records;
    }
//(rollbackFor = BaseException.class)
    @Override
    @Transactional
    public void CreateRecord(BorrowRecordDTO borrowRecordDTO) {
        BorrowRecord borrowRecord = new BorrowRecord();
        BeanUtils.copyProperties(borrowRecordDTO, borrowRecord);

        borrowRecord.setBorrowDate(LocalDate.now());
        borrowRecord.setStatus(BorrowStatusConstant.BORROWED);
        borrowRecord.setOverdueDays(0);
        borrowRecord.setFineAmount(0);
        Integer bookId = borrowRecord.getBookId();
        String message = CheckRecord(borrowRecordDTO);
        if (!message.equals(BorrowMessage.TURE)) {
            log.info("创建借书记录失败{}", message);
            throw new BaseException("创建借书记录失败: "+message);
        }
        Book book = new Book();
        book.setId(bookId);
        book.setStatus(BookStatusConstant.BORROWED);
        borrowMapper.createRecord(borrowRecord);
        Result r = bookClient.updateBook(book);
        if (r == null || r.getCode() != 1) {
            throw new BaseException("更新图书状态失败");
        }
        events.publishEvent(BorrowCreated.builder()
                .eventId(UUID.randomUUID().toString())
                .type("BorrowCreated")
                .occurredAt(Instant.now().toString())
                .borrowRecordId(borrowRecord.getId())
                .readerId(borrowRecord.getReaderId())
                .bookId(borrowRecord.getBookId())
                .borrowDate(borrowRecord.getBorrowDate())
                .dueDate(borrowRecord.getDueDate())
                .status(borrowRecord.getStatus())
                .build());

    }

    @Override
    @Transactional
    public void DeleteRecordById(Integer id) {
        BorrowRecord borrowRecord = borrowMapper.getBorrowRecordById(id);
        if(borrowRecord == null) throw new BaseException("记录不存在");
        Integer bookId = borrowRecord.getBookId();
        if (BorrowStatusConstant.OVERDUE.equals(borrowRecord.getStatus())||BorrowStatusConstant.BORROWED.equals(borrowRecord.getStatus())){
            Book book = new Book();
            book.setId(bookId);
            book.setStatus(BookStatusConstant.AVAILABLE);
            bookClient.updateBook(book);
        }
        borrowMapper.deleteRecordById(id);
    }

    @Override
    public void Update(BorrowRecord borrowRecord) {
        borrowMapper.updateRecordById(borrowRecord);
    }

    @Override
    public List<BorrowRecordVO> getBorrowRecordByName(String userName) {
        BorrowRecordVO query = new BorrowRecordVO();
        if (userName != null && !userName.isBlank()) {
            Result<UserVO> userVOResult = userClient.getUserByName(userName);
            UserVO userVO = userVOResult == null ? null : userVOResult.getData();
            if (userVO == null) {
                throw new BaseException("无相关数据");
            }
            query.setReaderId(userVO.getId());
        }
        List<BorrowRecordVO> records = borrowMapper.getBorrowRecord(query);
        if (records.isEmpty()) {
            log.info("查询失败，内容为空");
            throw new BaseException("无相关数据");
        }
        fillUserAndBook(records);
        return records;
    }

    /**
     * 借阅库只存 book_id / reader_id，姓名与书名分别通过 Feign 调用 user/book 服务补全。
     */
    private void fillUserAndBook(List<BorrowRecordVO> records) {
        if (records == null || records.isEmpty()) {
            return;
        }
        for (BorrowRecordVO record : records) {
            if (record.getReaderId() != null) {
                UserVO userVO = userClient.getUserById(record.getReaderId()).getData();
                if (userVO != null) {
                    record.setUserName(userVO.getName());
                }
            }
            if (record.getBookId() != null) {
                Book book = bookClient.getBookById(record.getBookId()).getData();
                if (book != null) {
                    record.setBookName(book.getTitle());
                }
            }
        }
    }

    @Override
    public String CheckRecord(BorrowRecordDTO borrowRecordDTO) {
        Integer bookId = borrowRecordDTO.getBookId();
        Integer readerId = borrowRecordDTO.getReaderId();

        Book book = bookClient.getBookById(bookId).getData();
        if (book == null) {
            return BorrowMessage.BOOK_NOT_FOUND;
        }
        if (BookStatusConstant.REMOVED.equals(book.getStatus())) {
            return BorrowMessage.BOOK_NOT_FOUND;
        }
        if (BookStatusConstant.BORROWED.equals(book.getStatus())) {
            return BorrowMessage.BOOK_NO_STOCK;
        }
        if (borrowMapper.countByReaderId(readerId) > 4) {
            return BorrowMessage.BORROW_LIMIT_EXCEEDED;
        }
        UserVO userVO = userClient.getUserById(readerId).getData();
        if (userVO == null) {
            return BorrowMessage.READER_NOT_FOUND;
        }
        if (UserConstant.STATUS_DISABLED.equals(userVO.getStatus())) {
             return BorrowMessage.READER_FROZEN;
        }
        return BorrowMessage.TURE;
    }

    @Override
    @Transactional
    public void ReturnBook(Integer id) {
        BorrowRecord record = borrowMapper.getBorrowRecordById(id);
        if(record == null) throw new BaseException("记录不存在");
        if (BorrowStatusConstant.RETURNED.equals(record.getStatus()) || BorrowStatusConstant.LOST.equals(record.getStatus())) {
            throw new BaseException("归还失败： 该记录处于已归还或丢失状态");
        }
        Book book = new Book();
        book.setId(record.getBookId());
        book.setStatus(BookStatusConstant.AVAILABLE);
        bookClient.updateBook(book);
        BorrowRecord borrowRecord = BorrowRecord.builder()
                .id(id)
                .status(BorrowStatusConstant.RETURNED)
                .returnDate(LocalDate.now())
                .build();
        borrowMapper.updateRecordById(borrowRecord);
    }

    @Override
    public PageResult pageSearch(BorrowPageDTO borrowPageDTO) {
        BorrowRecordVO borrowRecordVO = new BorrowRecordVO();
        BeanUtils.copyProperties(borrowPageDTO, borrowRecordVO);
        // name 属于用户库字段，SQL 不参与过滤，先按姓名换算出 readerId
        if (borrowPageDTO.getName() != null && !borrowPageDTO.getName().isBlank()) {
            Result<UserVO> userResult = userClient.getUserByName(borrowPageDTO.getName());
            UserVO user = userResult == null ? null : userResult.getData();
            if (user == null) {
                return new PageResult(0L, java.util.Collections.emptyList());
            }
            borrowRecordVO.setReaderId(user.getId());
        }
        PageHelper.startPage(borrowPageDTO.getPage(), borrowPageDTO.getPageSize());
        List<BorrowRecordVO> list = borrowMapper.getBorrowRecord(borrowRecordVO);
        fillUserAndBook(list);
        Page<BorrowRecordVO> p = (Page<BorrowRecordVO>) list;
        return new PageResult(p.getTotal(), p.getResult());
    }

    @Override
    public void test(Integer id) {
        List<ServiceInstance> serviceInstances = discoveryClient.getInstances("library-book");
        ServiceInstance serviceInstance = serviceInstances.get(RandomUtil.randomInt(serviceInstances.size()));
        ResponseEntity<Result> responseEntity = restTemplate.exchange(
                serviceInstance.getUri() + "/book/admin/{id}",
                HttpMethod.GET,
                null,
                new ParameterizedTypeReference<Result>() {},
                Map.of("id",id)
        );
        if(!responseEntity.getStatusCode().is2xxSuccessful()){
            return;
        }
        Result result = responseEntity.getBody();
        System.out.println(result.getData().toString());
    }
}
