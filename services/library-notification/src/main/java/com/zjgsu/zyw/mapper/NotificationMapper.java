package com.zjgsu.zyw.mapper;

import com.zjgsu.zyw.enity.Notification;
import org.apache.ibatis.annotations.Mapper;
import org.apache.ibatis.annotations.Param;

import java.util.List;

@Mapper
public interface NotificationMapper {

    /** 幂等前置检查：该事件是否已消费过 */
    int countByEventId(@Param("eventId") String eventId);

    /** 写入通知，依赖 event_id 唯一索引拦截并发重复 */
    int insert(Notification notification);

    /** 查询某读者的通知，按时间倒序 */
    List<Notification> listByReaderId(@Param("readerId") Integer readerId);
}
